require "mutex"
require "./protocol_services"

module ACP
  # Interface for handling reverse `fs/read_text_file` and `fs/write_text_file` requests from ACP agents.
  module FSHandler
    # Handlers implementing both operations may opt out of either at connection
    # setup. The client only registers methods it advertises.
    def fs_capabilities : Protocol::FSCapabilities
      Protocol::FSCapabilities.new(read_text_file: true, write_text_file: true)
    end

    abstract def read_text_file(params : Protocol::FSReadTextFileParams) : Protocol::FSReadTextFileResult
    abstract def write_text_file(params : Protocol::FSWriteTextFileParams) : Protocol::FSWriteTextFileResult
  end

  # Default filesystem handler reading and writing local files (with optional `line` / `limit` slicing).
  class LocalFSHandler
    include FSHandler

    def initialize(*, @writable : Bool = false)
    end

    def fs_capabilities : Protocol::FSCapabilities
      Protocol::FSCapabilities.new(read_text_file: true, write_text_file: @writable)
    end

    def read_text_file(params : Protocol::FSReadTextFileParams) : Protocol::FSReadTextFileResult
      raise JSON::RPC::InvalidParamsError.new("File not found: #{params.path}") unless File.exists?(params.path)

      content = File.read(params.path)
      if params.line || params.limit
        lines = content.lines
        start_idx = Math.max(0, (params.line || 1) - 1)
        sliced = if max = params.limit
                   lines[start_idx, max]? || [] of String
                 else
                   lines[start_idx..]? || [] of String
                 end
        content = sliced.join('\n')
      end

      Protocol::FSReadTextFileResult.new(content: content)
    rescue ex : JSON::RPC::Error
      raise ex
    rescue ex : File::Error
      raise JSON::RPC::Error.new(-32000, "Failed to read #{params.path}: #{ex.message}", cause: ex)
    end

    def write_text_file(params : Protocol::FSWriteTextFileParams) : Protocol::FSWriteTextFileResult
      raise JSON::RPC::InvalidParamsError.new("Local file writes are disabled") unless @writable
      dir = File.dirname(params.path)
      Dir.mkdir_p(dir) unless Dir.exists?(dir)
      File.write(params.path, params.content)
      Protocol::FSWriteTextFileResult.new
    rescue ex : File::Error
      raise JSON::RPC::Error.new(-32000, "Failed to write #{params.path}: #{ex.message}", cause: ex)
    end
  end

  # Interface for handling reverse `terminal/*` requests from ACP agents.
  module TerminalManager
    abstract def create(params : Protocol::TerminalCreateParams) : Protocol::TerminalCreateResult
    abstract def output(params : Protocol::TerminalOutputParams) : Protocol::TerminalOutputResult
    abstract def wait_for_exit(params : Protocol::TerminalWaitForExitParams) : Protocol::TerminalWaitForExitResult
    abstract def kill(params : Protocol::TerminalKillParams) : Protocol::TerminalKillResult
    abstract def release(params : Protocol::TerminalReleaseParams) : Protocol::TerminalReleaseResult
    abstract def close_all : Nil
  end

  # Default terminal manager spawning local subprocesses with buffered output capture.
  class LocalTerminalManager
    include TerminalManager

    private class ManagedTerminal
      getter process : Process
      getter done = Channel(Protocol::TerminalExitStatus).new(1)
      getter? truncated = false

      @buffer = IO::Memory.new
      @mutex = Mutex.new
      @exit_status : Protocol::TerminalExitStatus? = nil
      @output_limit : Int64?

      def initialize(@process : Process, reader : IO, @output_limit : Int64?)
        spawn do
          capture_output(reader)
        end
        spawn do
          status = @process.wait
          exit_info = if status.normal_exit?
                        Protocol::TerminalExitStatus.new(exit_code: status.exit_code)
                      else
                        Protocol::TerminalExitStatus.new(signal: status.exit_signal?.try(&.to_s))
                      end
          @mutex.synchronize { @exit_status = exit_info }
          @done.send(exit_info) rescue nil
        end
      end

      def snapshot : Protocol::TerminalOutputResult
        @mutex.synchronize do
          Protocol::TerminalOutputResult.new(
            output: @buffer.to_s,
            truncated: @truncated,
            exit_status: @exit_status
          )
        end
      end

      def wait_status : Protocol::TerminalExitStatus
        if existing = @mutex.synchronize { @exit_status }
          return existing
        end
        @done.receive
      end

      def kill : Nil
        @process.terminate rescue nil
      end

      private def capture_output(reader : IO) : Nil
        chunk = Bytes.new(4096)
        while (read_bytes = reader.read(chunk)) > 0
          slice = chunk[0, read_bytes]
          @mutex.synchronize do
            if limit = @output_limit
              remaining = limit - @buffer.size
              if remaining <= 0
                @truncated = true
              elsif slice.size > remaining
                @buffer.write(slice[0, remaining])
                @truncated = true
              else
                @buffer.write(slice)
              end
            else
              @buffer.write(slice)
            end
          end
        end
      rescue IO::Error
        # Stream closed
      ensure
        reader.close rescue nil
      end
    end

    @terminals = Hash(String, ManagedTerminal).new
    @mutex = Mutex.new
    @next_id = Atomic(Int64).new(0_i64)

    def create(params : Protocol::TerminalCreateParams) : Protocol::TerminalCreateResult
      out_r, out_w = IO.pipe
      env_map = {} of String => String
      if vars = params.env
        vars.each { |env_var| env_map[env_var.name] = env_var.value }
      end

      proc = Process.new(
        command: params.command,
        args: params.args || [] of String,
        env: env_map.empty? ? nil : env_map,
        chdir: params.cwd,
        output: out_w,
        error: out_w
      )
      out_w.close

      id = "term-#{@next_id.add(1_i64) + 1_i64}"
      managed = ManagedTerminal.new(proc, out_r, params.output_byte_limit)
      @mutex.synchronize { @terminals[id] = managed }
      Protocol::TerminalCreateResult.new(terminal_id: id)
    rescue ex
      raise JSON::RPC::Error.new(-32000, "Failed to create terminal '#{params.command}': #{ex.message}", cause: ex)
    end

    def output(params : Protocol::TerminalOutputParams) : Protocol::TerminalOutputResult
      fetch(params.terminal_id).snapshot
    end

    def wait_for_exit(params : Protocol::TerminalWaitForExitParams) : Protocol::TerminalWaitForExitResult
      status = fetch(params.terminal_id).wait_status
      Protocol::TerminalWaitForExitResult.new(exit_code: status.exit_code, signal: status.signal)
    end

    def kill(params : Protocol::TerminalKillParams) : Protocol::TerminalKillResult
      fetch(params.terminal_id).kill
      Protocol::TerminalKillResult.new
    end

    def release(params : Protocol::TerminalReleaseParams) : Protocol::TerminalReleaseResult
      managed = @mutex.synchronize { @terminals.delete(params.terminal_id) }
      managed.try(&.kill)
      Protocol::TerminalReleaseResult.new
    end

    def close_all : Nil
      all = @mutex.synchronize do
        vals = @terminals.values
        @terminals.clear
        vals
      end
      all.each(&.kill)
    end

    private def fetch(terminal_id : String) : ManagedTerminal
      @mutex.synchronize { @terminals[terminal_id]? } ||
        raise JSON::RPC::InvalidParamsError.new("Unknown terminalId: #{terminal_id}")
    end
  end
end
