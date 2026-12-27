module Git
  # Shared base for process-based transports (SSH and `file://`).
  # Manages the subprocess lifecycle; subclasses implement `open` via `spawn_process`.
  abstract class Transport::Pipe < Transport::Base
    @process : Process?
    @stdin : IO::FileDescriptor?
    @stdout : IO::FileDescriptor?
    @stderr : IO::FileDescriptor?

    @stderr_text : Channel(String)?

    def close : Nil
      proc = @process
      return unless proc
      @process = nil
      status = finish(proc)
      unless status.success?
        reason = status.exit_code?.try { |code| "exit #{code}" } || status.to_s
        raise TransportError.new("#{command_name} failed (#{reason}): #{stderr_text}")
      end
    ensure
      @stderr.try &.close
    end

    def abort : Nil
      proc = @process
      return unless proc
      @process = nil
      proc.terminate rescue nil
      finish(proc)
    ensure
      @stderr.try &.close
    end

    # Closes both pipes first, so that a process blocked on either of them can exit.
    private def finish(proc : Process) : Process::Status
      @stdin.try &.close rescue nil
      @stdout.try &.close
      proc.wait
    end

    # Returns what the exited process wrote to stderr. A background process may keep
    # the pipe open (ssh with ControlPersist), so this does not wait for long.
    private def stderr_text : String
      channel = @stderr_text
      return "" unless channel
      select
      when text = channel.receive
        text.strip
      when timeout(1.second)
        ""
      end
    end

    # Returns the writable subprocess stdin. Raises `TransportError` if `open` was not called.
    def stdin! : IO::FileDescriptor
      @stdin || raise TransportError.new("#{command_name} transport not open — call open first")
    end

    # Returns the readable subprocess stdout. Raises `TransportError` if `open` was not called.
    def stdout! : IO::FileDescriptor
      @stdout || raise TransportError.new("#{command_name} transport not open — call open first")
    end

    def request(body : Bytes, &blk : IO ->) : Nil
      stdin!.write(body)
      stdin!.flush
      blk.call(stdout!)
    end

    def handshake_io : IO
      stdout!
    end

    def stateless? : Bool
      false
    end

    protected def spawn_process(
      command : String,
      args : Array(String),
      env : Hash(String, String)? = nil,
    ) : Nil
      stderr, child_stderr = IO.pipe(write_blocking: true)
      proc = Process.new(command, args: args,
        env: env,
        input: Process::Redirect::Pipe,
        output: Process::Redirect::Pipe,
        error: child_stderr)
      @process = proc
      @stdin = proc.input
      @stdout = proc.output
      @stderr = stderr
      # Read stderr all the time, the process would block once the pipe is full.
      @stderr_text = channel = Channel(String).new(1)
      spawn do
        text = IO::Memory.new
        IO.copy(stderr, text) rescue nil
        channel.send(text.to_s)
      end
    rescue ex : IO::Error
      stderr.try &.close
      raise TransportError.new("Cannot run #{command}: #{ex.message}", cause: ex)
    ensure
      child_stderr.try &.close
    end

    private abstract def command_name : String
  end
end
