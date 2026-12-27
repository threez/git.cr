require "../spec_helper"
require "http/server"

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
  File.write(File.join(dir, ".gitmodules"), "[submodule \"#{path}\"]\n\tpath = #{path}\n\turl = #{url}\n")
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
end
