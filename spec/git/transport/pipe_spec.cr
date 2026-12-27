require "../../spec_helper"

# Minimal concrete subclass for testing Transport::Pipe in isolation.
private class TestPipe < Git::Transport::Pipe
  def open : Nil
  end

  def spawn_failing_process : Nil
    spawn_process("sh", ["-c", "exit 1"])
  end

  private def command_name : String
    "test"
  end
end

# Subclass that spawns `cat` — echoes stdin to stdout — for request tests.
private class TestPipeEcho < Git::Transport::Pipe
  def open : Nil
    spawn_process("cat", [] of String)
  end

  private def command_name : String
    "cat"
  end
end

# Subclass that runs an arbitrary shell script.
private class TestPipeShell < Git::Transport::Pipe
  def initialize(@script : String)
  end

  def open : Nil
    spawn_process("sh", ["-c", @script])
  end

  private def command_name : String
    "sh"
  end
end

describe Git::Transport::Pipe do
  it "stdin! raises TransportError before open is called" do
    transport = TestPipe.new
    expect_raises(Git::TransportError, /not open/) do
      transport.stdin!
    end
  end

  it "stdout! raises TransportError before open is called" do
    transport = TestPipe.new
    expect_raises(Git::TransportError, /not open/) do
      transport.stdout!
    end
  end

  it "close raises TransportError when subprocess exits with non-zero status" do
    transport = TestPipe.new
    transport.spawn_failing_process
    expect_raises(Git::TransportError, /exit/) do
      transport.close
    end
  end

  describe "#request" do
    it "writes body to stdin and yields stdout" do
      transport = TestPipeEcho.new
      transport.open
      received = ""
      transport.request("ping".to_slice) do |io|
        buf = Bytes.new(4)
        io.read_fully(buf)
        received = String.new(buf)
      end
      transport.close
      received.should eq("ping")
    end
  end

  it "reports what the subprocess wrote to stderr" do
    transport = TestPipeShell.new("echo reason >&2; exit 3")
    transport.open
    expect_raises(Git::TransportError, /exit 3\): reason/) { transport.close }
  end

  it "does not block when the subprocess fills the stderr pipe" do
    transport = TestPipeShell.new("head -c 300000 /dev/zero >&2; echo done")
    transport.open
    spawn { sleep 5.seconds; transport.abort }
    transport.stdout!.gets.should eq("done")
    transport.close
  end

  it "abort ends a subprocess that is still running" do
    transport = TestPipeShell.new("exec sleep 30")
    transport.open
    started = Time.utc
    transport.abort
    (Time.utc - started).should be < 5.seconds
  end
end
