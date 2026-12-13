require "json-rpc"
require "./version"
require "./types"
require "./protocol"
require "./protocol_services"
require "./client_services"

module ACP
  # Persistent, multi-turn ACP client connection supporting the complete ACP v1 protocol:
  # `initialize`, `authenticate`, `session/new`, `session/load`, `session/prompt`,
  # `session/set_mode`, `session/set_config_option`, `session/list`, `session/resume`,
  # `session/fork`, `session/close`, `session/cancel`, plus reverse `session/request_permission`,
  # `fs/*`, and `terminal/*` client capabilities.
  class ClientSession
    alias UpdateHandler = Proc(Protocol::SessionUpdateParams, Nil)
    alias PermissionHandler = Proc(Protocol::PermissionRequestParams, Protocol::PermissionResponseResult)

    getter connection : JSON::RPC::Connection
    getter client_info : ClientInfo
    getter fs_handler : FSHandler?
    getter terminal_manager : TerminalManager?
    getter init_result : Protocol::InitializeResult? = nil

    @update_handlers = [] of UpdateHandler
    @permission_handler : PermissionHandler?
    @process : Process?
    @extra_ios : Array(IO)

    def initialize(
      transport : JSON::RPC::Transport,
      *,
      @client_info : ClientInfo = ClientInfo.new,
      @permission_handler : PermissionHandler? = nil,
      @fs_handler : FSHandler? = nil,
      @terminal_manager : TerminalManager? = nil,
      @process : Process? = nil,
      @extra_ios : Array(IO) = [] of IO,
    )
      @connection = JSON::RPC::Connection.new(transport)
      register_reverse_handlers
      @connection.start
    end

    # Registers a callback invoked on every incoming `session/update` notification.
    def on_update(&block : Protocol::SessionUpdateParams -> Nil) : self
      @update_handlers << block
      self
    end

    # Builds `ClientCapabilities` matching the configured `fs_handler` and `terminal_manager`.
    def client_capabilities : Protocol::ClientCapabilities
      fs_cap = @fs_handler ? Protocol::FSCapabilities.new(read_text_file: true, write_text_file: true) : nil
      term_cap = @terminal_manager ? true : nil
      Protocol::ClientCapabilities.new(fs: fs_cap, terminal: term_cap)
    end

    def initialize_agent : Protocol::InitializeResult
      res = call_rpc("initialize") do
        @connection.call(
          Protocol::INITIALIZE,
          Protocol::InitializeParams.new(@client_info, client_capabilities: client_capabilities)
        )
      end
      @init_result = res
      res
    end

    def authenticate(method_id : String) : Protocol::AuthenticateResult
      call_rpc("authenticate") do
        @connection.call(Protocol::AUTHENTICATE, Protocol::AuthenticateParams.new(method_id))
      end
    end

    def new_session(
      cwd : String = Dir.current,
      mcp_servers : Array(MCPServerConfig) = [] of MCPServerConfig,
      model : String? = nil,
    ) : Protocol::SessionNewResult
      entries = mcp_servers.map { |cfg| Protocol::MCPServerEntry.from_config(cfg) }
      call_rpc("session/new") do
        @connection.call(Protocol::SESSION_NEW, Protocol::SessionNewParams.new(cwd: cwd, mcp_servers: entries, model: model))
      end
    end

    def load_session(
      session_id : String,
      cwd : String = Dir.current,
      mcp_servers : Array(MCPServerConfig) = [] of MCPServerConfig,
    ) : Protocol::SessionLoadResult
      entries = mcp_servers.map { |cfg| Protocol::MCPServerEntry.from_config(cfg) }
      call_rpc("session/load") do
        @connection.call(Protocol::SESSION_LOAD, Protocol::SessionLoadParams.new(session_id: session_id, cwd: cwd, mcp_servers: entries))
      end
    end

    def prompt(session_id : String, text : String) : Protocol::SessionPromptResult
      prompt(session_id, [Protocol::PromptContent.text(text)])
    end

    def prompt(session_id : String, content : Array(Protocol::PromptContent)) : Protocol::SessionPromptResult
      call_rpc("session/prompt") do
        @connection.call(Protocol::SESSION_PROMPT, Protocol::SessionPromptParams.new(session_id: session_id, prompt: content))
      end
    end

    def set_mode(session_id : String, mode_id : String) : Protocol::SessionSetModeResult
      call_rpc("session/set_mode") do
        @connection.call(Protocol::SESSION_SET_MODE, Protocol::SessionSetModeParams.new(session_id: session_id, mode_id: mode_id))
      end
    end

    def set_config_option(session_id : String, config_id : String, value : String) : Protocol::SetConfigOptionResult
      call_rpc("session/set_config_option") do
        @connection.call(Protocol::SET_CONFIG_OPTION, Protocol::SetConfigOptionParams.new(session_id: session_id, config_id: config_id, value: value))
      end
    end

    def list_sessions(cwd : String? = nil, cursor : String? = nil) : Protocol::SessionListResult
      call_rpc("session/list") do
        @connection.call(Protocol::SESSION_LIST, Protocol::SessionListParams.new(cwd: cwd, cursor: cursor))
      end
    end

    def resume_session(
      session_id : String,
      cwd : String = Dir.current,
      mcp_servers : Array(MCPServerConfig) = [] of MCPServerConfig,
    ) : Protocol::SessionResumeResult
      entries = mcp_servers.map { |cfg| Protocol::MCPServerEntry.from_config(cfg) }
      call_rpc("session/resume") do
        @connection.call(Protocol::SESSION_RESUME, Protocol::SessionResumeParams.new(session_id: session_id, cwd: cwd, mcp_servers: entries))
      end
    end

    def fork_session(
      session_id : String,
      cwd : String = Dir.current,
      mcp_servers : Array(MCPServerConfig) = [] of MCPServerConfig,
    ) : Protocol::SessionForkResult
      entries = mcp_servers.map { |cfg| Protocol::MCPServerEntry.from_config(cfg) }
      call_rpc("session/fork") do
        @connection.call(Protocol::SESSION_FORK, Protocol::SessionForkParams.new(session_id: session_id, cwd: cwd, mcp_servers: entries))
      end
    end

    def close_session(session_id : String) : Protocol::SessionCloseResult
      call_rpc("session/close") do
        @connection.call(Protocol::SESSION_CLOSE, Protocol::SessionCloseParams.new(session_id: session_id))
      end
    end

    def cancel(session_id : String) : Nil
      @connection.notify(Protocol::SESSION_CANCEL, Protocol::SessionCancelParams.new(session_id: session_id))
    end

    def close : Nil
      @terminal_manager.try(&.close_all)
      @connection.close
      @extra_ios.each { |io| io.close rescue nil }
      if proc = @process
        proc.terminate rescue nil
        proc.wait rescue nil
      end
    end

    private def register_reverse_handlers : Nil
      @connection.handle(Protocol::REQUEST_PERMISSION) do |params|
        if handler = @permission_handler
          handler.call(params)
        else
          default_permission_decision(params)
        end
      end

      @connection.on(Protocol::SESSION_UPDATE) do |params|
        @update_handlers.each(&.call(params))
      end

      if fs = @fs_handler
        @connection.handle(Protocol::FS_READ_TEXT_FILE) { |params| fs.read_text_file(params) }
        @connection.handle(Protocol::FS_WRITE_TEXT_FILE) { |params| fs.write_text_file(params) }
      end

      if term = @terminal_manager
        @connection.handle(Protocol::TERMINAL_CREATE) { |params| term.create(params) }
        @connection.handle(Protocol::TERMINAL_OUTPUT) { |params| term.output(params) }
        @connection.handle(Protocol::TERMINAL_WAIT_FOR_EXIT) { |params| term.wait_for_exit(params) }
        @connection.handle(Protocol::TERMINAL_KILL) { |params| term.kill(params) }
        @connection.handle(Protocol::TERMINAL_RELEASE) { |params| term.release(params) }
      end
    end

    private def default_permission_decision(params : Protocol::PermissionRequestParams) : Protocol::PermissionResponseResult
      chosen = params.options.find { |opt| opt.kind == "allow_always" } ||
               params.options.find { |opt| opt.kind == "allow_once" } ||
               params.options.first?

      outcome = if opt = chosen
                  Protocol::PermissionOutcome.selected(opt.option_id)
                else
                  Protocol::PermissionOutcome.cancelled
                end
      Protocol::PermissionResponseResult.new(outcome)
    end

    private def call_rpc(step : String, &)
      yield
    rescue ex : JSON::RPC::RemoteError
      if step == "session/new" && ex.code == -32000 && (methods = @init_result.try(&.auth_methods)) && !methods.empty?
        ids = methods.map(&.id).join(", ")
        raise Error.new("ACP #{step} failed: #{ex.message} (available authMethods: #{ids})", cause: ex)
      end
      raise Error.new("ACP #{step} failed: #{ex.to_error_object.to_json}", cause: ex)
    rescue ex : JSON::RPC::TransportError
      raise Error.new("ACP connection closed during #{step}: #{ex.message}", cause: ex)
    end
  end
end
