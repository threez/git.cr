require "../spec_helper"

private def git(dir : String, *args : String) : String
  output = IO::Memory.new
  status = Process.run("git", args.to_a, chdir: dir, output: output, error: Process::Redirect::Close)
  raise "git #{args.join(" ")} failed in #{dir}" unless status.success?
  output.to_s
end

private def commit_all(dir : String, message : String) : String
  git(dir, "add", "-A")
  git(dir, "commit", "-m", message)
  git(dir, "rev-parse", "HEAD").strip
end

# Creates a non-bare source repository on branch `main` that can be cloned by path.
private def init_source(dir : String) : Nil
  Dir.mkdir_p(dir)
  git(dir, "init", "-b", "main")
  git(dir, "config", "user.email", "test@example.com")
  git(dir, "config", "user.name", "Test")
end

private def add_gitlink(dir : String, path : String, url : String, oid : String) : Nil
  File.write(File.join(dir, ".gitmodules"), mode: "a", content: "[submodule \"#{path}\"]\n\tpath = #{path}\n\turl = #{url}\n")
  git(dir, "add", ".gitmodules")
  git(dir, "update-index", "--add", "--cacheinfo", "160000,#{oid},#{path}")
  git(dir, "commit", "-m", "Add submodule")
end

# Serves one canned body per URL path suffix and records the requests.
private def with_canned_server(info_refs : String, upload_pack : String, & : Int32, Array(HTTP::Request) ->) : Nil
  requests = [] of HTTP::Request
  server = HTTP::Server.new do |ctx|
    requests << ctx.request
    advertise = ctx.request.path.ends_with?("/info/refs")
    kind = advertise ? "advertisement" : "result"
    ctx.response.headers["Content-Type"] = "application/x-git-upload-pack-#{kind}"
    ctx.response.print(advertise ? info_refs : upload_pack)
  end
  address = server.bind_tcp("127.0.0.1", 0)
  spawn server.listen
  begin
    yield address.port, requests
  ensure
    server.close
  end
end

private def pkt(line : String) : String
  "%04x%s" % {line.bytesize + 4, line}
end

# Returns a pack with everything reachable from HEAD of the repository at *dir*.
private def pack_of(dir : String) : String
  output = IO::Memory.new
  Process.run("git", ["pack-objects", "--stdout", "--revs", "-q"], chdir: dir,
    input: IO::Memory.new("HEAD\n"), output: output)
  output.to_s
end

describe "Git::Client regressions", tags: "integration" do
  root = uninitialized String

  around_each do |example|
    root = spec_tmp("client-regression")
    Dir.mkdir_p(root)
    begin
      example.run
    ensure
      FileUtils.rm_rf(root)
    end
  end

  it "clones a submodule declared with a relative URL" do
    init_source(File.join(root, "sub"))
    File.write(File.join(root, "sub", "hello.txt"), "sub\n")
    oid = commit_all(File.join(root, "sub"), "init")
    init_source(File.join(root, "parent"))
    add_gitlink(File.join(root, "parent"), "vendor/sub", "../sub", oid)

    Git.clone("file://#{root}/parent", File.join(root, "clone"))
    File.read(File.join(root, "clone", "vendor", "sub", "hello.txt")).should eq("sub\n")
  end

  it "sends credentials only to submodules on the same server as the parent" do
    backend = git_http_backend_path
    pending! "git-http-backend not found" unless backend

    init_source(File.join(root, "sub"))
    File.write(File.join(root, "sub", "hello.txt"), "sub\n")
    oid = commit_all(File.join(root, "sub"), "init")
    trusted = [] of HTTP::Request
    foreign = [] of HTTP::Request

    with_git_http_server(root, backend, foreign) do |foreign_port|
      init_source(File.join(root, "parent"))
      add_gitlink(File.join(root, "parent"), "own", "../sub", oid)
      add_gitlink(File.join(root, "parent"), "other", "http://127.0.0.1:#{foreign_port}/sub", oid)

      with_git_http_server(root, backend, trusted) do |port|
        Git.clone("http://127.0.0.1:#{port}/parent", File.join(root, "clone"), credentials: Git.bearer("secret"))
      end
    end

    trusted.select(&.path.starts_with?("/sub/")).map(&.headers["Authorization"]?).uniq!.should eq(["Bearer secret"])
    foreign.should_not be_empty
    foreign.compact_map(&.headers["Authorization"]?).should be_empty
  end

  it "ignores advertised refs with names that would leave the git directory" do
    init_source(File.join(root, "src"))
    File.write(File.join(root, "src", "a.txt"), "a\n")
    oid = commit_all(File.join(root, "src"), "init")
    refs = String.build do |io|
      io << pkt("# service=git-upload-pack\n") << "0000"
      io << pkt("#{oid} HEAD\0ofs-delta\n") << pkt("#{oid} refs/heads/main\n")
      io << pkt("#{oid} refs/heads/../../../../pwned\n") << "0000"
    end

    with_canned_server(refs, pkt("NAK\n") + pack_of(File.join(root, "src"))) do |port, _|
      Git::Client.clone("http://127.0.0.1:#{port}/r.git", Git.safe_fs(File.join(root, "clone")),
        git_dir: Git.fs(File.join(root, "gitdir")))
    end

    File.read(File.join(root, "clone", "a.txt")).should eq("a\n")
    File.exists?(File.join(root, "pwned")).should be_false
    File.read(File.join(root, "gitdir", "packed-refs")).should_not contain("pwned")
  end

  it "pulls added, changed and deleted symlinks and mode-only changes" do
    src = File.join(root, "src")
    clone = File.join(root, "clone")
    init_source(src)
    File.write(File.join(src, "a.txt"), "a\n")
    File.write(File.join(src, "run.sh"), "true\n")
    File.write(File.join(src, "was_file"), "x\n")
    File.symlink("a.txt", File.join(src, "gone"))
    File.symlink("a.txt", File.join(src, "moved"))
    File.symlink("a.txt", File.join(src, "was_link"))
    commit_all(src, "one")
    Git.clone("file://#{src}", clone)

    %w[gone moved was_link was_file].each { |name| File.delete(File.join(src, name)) }
    File.symlink("run.sh", File.join(src, "moved"))
    File.symlink("run.sh", File.join(src, "added"))
    File.symlink("run.sh", File.join(src, "was_file"))
    File.write(File.join(src, "was_link"), "y\n")
    File.chmod(File.join(src, "run.sh"), 0o755)
    commit_all(src, "two")
    Git.pull(clone)

    File.symlink?(File.join(clone, "gone")).should be_false
    %w[moved added was_file].each { |name| File.readlink(File.join(clone, name)).should eq("run.sh") }
    File.symlink?(File.join(clone, "was_link")).should be_false
    File.read(File.join(clone, "was_link")).should eq("y\n")
    File::Info.executable?(File.join(clone, "run.sh")).should be_true
  end

  it "pulls the deletion of a file whose directory is already gone locally" do
    src = File.join(root, "src")
    clone = File.join(root, "clone")
    init_source(src)
    File.write(File.join(src, "a.txt"), "a\n")
    Dir.mkdir(File.join(src, "dir"))
    File.write(File.join(src, "dir", "b.txt"), "b\n")
    commit_all(src, "one")
    Git.clone("file://#{src}", clone)
    FileUtils.rm_rf(File.join(src, "dir"))
    commit_all(src, "two")

    FileUtils.rm_rf(File.join(clone, "dir"))
    Git.pull(clone)
    File.exists?(File.join(clone, "a.txt")).should be_true
  end

  it "pulls into a working tree reached through a symlink" do
    src = File.join(root, "src")
    init_source(src)
    File.write(File.join(src, "a.txt"), "a\n")
    commit_all(src, "one")
    Git.clone("file://#{src}", File.join(root, "clone"))
    File.symlink("clone", File.join(root, "current"))

    File.write(File.join(src, "a.txt"), "b\n")
    commit_all(src, "two")
    Git.pull(File.join(root, "current"))
    File.read(File.join(root, "clone", "a.txt")).should eq("b\n")
  end

  it "pulls into a directory whose name contains glob characters" do
    src = File.join(root, "src")
    clone = File.join(root, "app[1]{a,b}")
    init_source(src)
    File.write(File.join(src, "a.txt"), "a\n")
    commit_all(src, "one")
    Git.clone("file://#{src}", clone)
    File.write(File.join(src, "a.txt"), "b\n")
    commit_all(src, "two")
    Git.pull(clone)
    File.read(File.join(clone, "a.txt")).should eq("b\n")
  end

  it "updates a submodule that is pinned to an older commit (detached HEAD)" do
    sub = File.join(root, "sub")
    parent = File.join(root, "parent")
    clone = File.join(root, "clone")
    init_source(sub)
    oids = %w[one two three].map do |version|
      File.write(File.join(sub, "version"), version)
      commit_all(sub, version)
    end
    init_source(parent)
    add_gitlink(parent, "sub", "../sub", oids[0])
    Git.clone("file://#{parent}", clone)
    File.read(File.join(clone, "sub", "version")).should eq("one")

    File.write(File.join(sub, "version"), "four")
    oids << commit_all(sub, "four")
    {oids[1] => "two", oids[3] => "four"}.each do |oid, version|
      git(parent, "update-index", "--cacheinfo", "160000,#{oid},sub")
      git(parent, "commit", "-m", "Pin #{version}")
      Git.pull(clone)
      File.read(File.join(clone, "sub", "version")).should eq(version)
    end
  end

  it "clones a submodule on pull when the clone skipped it" do
    sub = File.join(root, "sub")
    parent = File.join(root, "parent")
    clone = File.join(root, "clone")
    init_source(sub)
    File.write(File.join(sub, "version"), "one")
    first = commit_all(sub, "one")
    File.write(File.join(sub, "version"), "two")
    second = commit_all(sub, "two")
    init_source(parent)
    add_gitlink(parent, "sub", "../sub", first)
    Git.clone("file://#{parent}", clone, submodules: false)

    git(parent, "update-index", "--cacheinfo", "160000,#{second},sub")
    git(parent, "commit", "-m", "Pin two")
    Git.pull(clone)
    File.read(File.join(clone, "sub", "version")).should eq("two")
  end

  it "leaves the working tree and HEAD alone when pulling another branch" do
    src = File.join(root, "src")
    clone = File.join(root, "clone")
    init_source(src)
    File.write(File.join(src, "a.txt"), "a\n")
    old = commit_all(src, "one")
    git(src, "branch", "other")
    Git.clone("file://#{src}", clone)

    git(src, "checkout", "other")
    File.write(File.join(src, "a.txt"), "other\n")
    new = commit_all(src, "two")
    repo = Git.pull(clone, branch: "other")

    repo.branch_tip("other").to_hex.should eq(new)
    repo.read_head_oid.to_hex.should eq(old)
    File.read(File.join(clone, "a.txt")).should eq("a\n")
    File.read(File.join(clone, ".git", "logs", "HEAD")).should_not contain(new)
  end

  it "does not store a pack when there is nothing to pull" do
    src = File.join(root, "src")
    clone = File.join(root, "clone")
    init_source(src)
    File.write(File.join(src, "a.txt"), "a\n")
    commit_all(src, "one")
    Git.clone("file://#{src}", clone)
    packs = Dir.children(File.join(clone, ".git", "objects", "pack")).sort!
    Git.pull(clone)
    Dir.children(File.join(clone, ".git", "objects", "pack")).sort!.should eq(packs)
  end

  it "records only refs whose objects were fetched, so git can use the clone" do
    src = File.join(root, "src")
    clone = File.join(root, "clone")
    init_source(src)
    File.write(File.join(src, "a.txt"), "a\n")
    commit_all(src, "one")
    git(src, "-c", "tag.gpgSign=false", "tag", "-a", "v1", "-m", "v1")
    git(src, "checkout", "-b", "unrelated")
    File.write(File.join(src, "b.txt"), "b\n")
    commit_all(src, "two")
    git(src, "checkout", "main")
    Git.clone("file://#{src}", clone)

    git(clone, "fsck")
    git(clone, "rev-parse", "v1^{commit}").should eq(git(src, "rev-parse", "main"))
    git(clone, "fetch")
    git(clone, "rev-parse", "origin/unrelated").should eq(git(src, "rev-parse", "unrelated"))
  end

  it "can be retried after a failed clone" do
    src = File.join(root, "src")
    init_source(src)
    File.write(File.join(src, "a.txt"), "a\n")
    commit_all(src, "one")
    existing = File.join(root, "existing")
    Dir.mkdir(existing)
    File.write(File.join(existing, "mine.txt"), "keep\n")

    [File.join(root, "fresh"), existing].each do |dir|
      expect_raises(Git::TransportError, /does not appear to be a git repository/) do
        Git.clone("file://#{root}/missing", dir)
      end
      expect_raises(Git::Error, /not found on remote/) { Git.clone("file://#{src}", dir, branch: "nope") }
    end
    Dir.exists?(File.join(root, "fresh")).should be_false
    Dir.children(existing).should eq(["mine.txt"])

    git_dir = File.join(root, "gitdir")
    expect_raises(Git::Error) do
      Git::Client.clone("file://#{src}", Git.safe_fs(existing), branch: "nope", git_dir: Git.fs(git_dir))
    end
    Dir.exists?(git_dir).should be_false
    Git.clone("file://#{src}", existing)
    File.read(File.join(existing, "a.txt")).should eq("a\n")
  end
end
