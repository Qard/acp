require "json-rpc"
require "./version"
require "./types"
require "./protocol"

module ACP
  # General-purpose Agent Client Protocol (ACP) JSON-RPC 2.0 client built on `JSON::RPC::Connection`.
  # Works uniformly with `@agentclientprotocol/codex-acp`, `@agentclientprotocol/claude-agent-acp`,
  # `agy acp`, and custom local ACP servers, with optional MCP server attachment.
  class Client
    alias ProgressCallback = Proc(String, String?, Nil) # (status_note, optional_tool_title)
    alias PermissionHandler = Proc(Protocol::PermissionRequestParams, Protocol::PermissionResponseResult)

    getter name : String
    getter command : String
    getter command_args : Array(String)
    getter client_info : ClientInfo
    getter auth_method : String?

    def initialize(
      @name : String,
      @command : String,
      @command_args : Array(String) = [] of String,
      @client_info : ClientInfo = ClientInfo.new,
      @auth_method : String? = nil,
    )
    end

    def self.for_profile(
      profile : AgentProfile,
      client_info : ClientInfo = ClientInfo.new,
      auth_method : String? = nil,
    ) : Client
      cmd = profile.command
      raise Error.new("ACP agent '#{profile.label}' is not available: #{profile.note}") unless profile.ready? && cmd
      new(profile.id, cmd, profile.args, client_info, auth_method: auth_method)
    end

    def build_initialize_request(id : Int32 | Int64) : String
      params = Protocol::InitializeParams.new(@client_info)
      Protocol::INITIALIZE.build_request(id.to_i64, params).to_json
    end

    def build_session_new_request(
      id : Int32 | Int64,
      work_dir : String,
      mcp_servers : Array(MCPServerConfig) = [] of MCPServerConfig,
      model : String? = nil,
    ) : String
      entries = mcp_servers.map { |cfg| Protocol::MCPServerEntry.from_config(cfg) }
      params = Protocol::SessionNewParams.new(cwd: work_dir, mcp_servers: entries, model: model)
      Protocol::SESSION_NEW.build_request(id.to_i64, params).to_json
    end

    def build_prompt_request(id : Int32 | Int64, session_id : String, system_prompt : String, user_prompt : String) : String
      full_text = if system_prompt.empty?
                    user_prompt
                  else
                    "#{system_prompt}\n\n---\n\n#{user_prompt}"
                  end
      params = Protocol::SessionPromptParams.new(
        session_id: session_id,
        prompt: [Protocol::PromptContent.text(full_text)]
      )
      Protocol::SESSION_PROMPT.build_request(id.to_i64, params).to_json
    end

    # Default policy for reverse `session/request_permission` requests from ACP agents:
    # selects `allow_always`, falling back to `allow_once` or the first available option.
    def default_permission_response(params : Protocol::PermissionRequestParams) : Protocol::PermissionResponseResult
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

    # Quick handshake test: spawns the ACP adapter, runs `initialize`, and shuts down cleanly.
    def test_connection(work_dir : String = Dir.current) : Tuple(Bool, String)
      in_r, in_w = IO.pipe
      out_r, out_w = IO.pipe
      stderr_buf = IO::Memory.new

      proc = spawn_adapter(work_dir, in_r, out_w, stderr_buf)
      conn = JSON::RPC::Connection.new(JSON::RPC::Transports::Line.new(out_r, in_w))
      conn.handle(Protocol::REQUEST_PERMISSION) { |params| default_permission_response(params) }
      conn.start

      begin
        resp = conn.call(Protocol::INITIALIZE, Protocol::InitializeParams.new(@client_info))
        {true, format_connected_label(resp.agent_info)}
      rescue ex : JSON::RPC::RemoteError
        {false, "ACP (#{@name}) initialize error: #{ex.to_error_object.to_json}"}
      rescue ex
        {false, format_handshake_error(ex, stderr_buf)}
      ensure
        conn.close
        cleanup_process(proc, in_w, out_r)
      end
    end

    # Lists models and reasoning (`thought_level`) options advertised by the ACP agent
    # in a single `initialize` + `session/new` handshake over any `JSON::RPC::Transport`.
    def list_session_options_on_transport(
      transport : JSON::RPC::Transport,
      work_dir : String = Dir.current,
    ) : SessionOptions
      conn = JSON::RPC::Connection.new(transport)
      conn.handle(Protocol::REQUEST_PERMISSION) { |params| default_permission_response(params) }
      conn.start

      begin
        init_res = call_step("initialize") do
          conn.call(Protocol::INITIALIZE, Protocol::InitializeParams.new(@client_info))
        end
        authenticate_if_configured(conn, @auth_method)
        sess_res = open_session(conn, init_res, Protocol::SessionNewParams.new(cwd: work_dir))
        SessionOptions.new(
          models: sess_res.extract_models,
          thought_levels: sess_res.extract_thought_levels,
          modes: sess_res.extract_modes
        )
      ensure
        conn.close
      end
    end

    # Lists models and reasoning (`thought_level`) options over an IO stream pair.
    def list_session_options_on_streams(
      to_agent : IO,
      from_agent : IO,
      work_dir : String = Dir.current,
    ) : SessionOptions
      list_session_options_on_transport(JSON::RPC::Transports::Line.new(from_agent, to_agent), work_dir: work_dir)
    end

    # Spawns the local ACP adapter, queries its advertised models and reasoning levels
    # in a single handshake, and terminates the subprocess cleanly.
    def list_session_options(work_dir : String = Dir.current) : SessionOptions
      in_r, in_w = IO.pipe
      out_r, out_w = IO.pipe
      stderr_buf = IO::Memory.new

      proc = spawn_adapter(work_dir, in_r, out_w, stderr_buf)

      begin
        list_session_options_on_streams(in_w, out_r, work_dir: work_dir)
      rescue ex
        tail = stderr_buf.to_s.strip
        if tail.empty?
          raise ex
        else
          raise Error.new("#{ex.message}\nSTDERR:\n#{tail[-1500..]}", cause: ex)
        end
      ensure
        cleanup_process(proc, in_w, out_r)
      end
    end

    # Lists models advertised by the ACP agent over any `JSON::RPC::Transport`.
    def list_models_on_transport(
      transport : JSON::RPC::Transport,
      work_dir : String = Dir.current,
    ) : Array(ModelInfo)
      list_session_options_on_transport(transport, work_dir: work_dir).models
    end

    # Lists models advertised by the ACP agent over an IO stream pair.
    def list_models_on_streams(
      to_agent : IO,
      from_agent : IO,
      work_dir : String = Dir.current,
    ) : Array(ModelInfo)
      list_session_options_on_streams(to_agent, from_agent, work_dir: work_dir).models
    end

    # Spawns the local ACP adapter, queries its advertised models via `initialize` + `session/new`,
    # and terminates the subprocess cleanly.
    def list_models(work_dir : String = Dir.current) : Array(ModelInfo)
      list_session_options(work_dir: work_dir).models
    end

    # Lists reasoning (`thought_level`) choices advertised by the ACP agent over any `JSON::RPC::Transport`.
    def list_thought_levels_on_transport(
      transport : JSON::RPC::Transport,
      work_dir : String = Dir.current,
    ) : Array(ConfigChoice)
      list_session_options_on_transport(transport, work_dir: work_dir).thought_levels
    end

    # Lists reasoning (`thought_level`) choices over an IO stream pair.
    def list_thought_levels_on_streams(
      to_agent : IO,
      from_agent : IO,
      work_dir : String = Dir.current,
    ) : Array(ConfigChoice)
      list_session_options_on_streams(to_agent, from_agent, work_dir: work_dir).thought_levels
    end

    # Spawns the local ACP adapter and returns its advertised reasoning (`thought_level`) choices.
    def list_thought_levels(work_dir : String = Dir.current) : Array(ConfigChoice)
      list_session_options(work_dir: work_dir).thought_levels
    end

    private def spawn_adapter(work_dir : String, input : IO, output : IO, stderr : IO) : Process
      proc = Process.new(
        command: @command,
        args: @command_args,
        chdir: Dir.exists?(work_dir) ? work_dir : Dir.current,
        input: input,
        output: output,
        error: stderr
      )
      input.close
      output.close
      proc
    end

    private def cleanup_process(proc : Process, in_w : IO, out_r : IO) : Nil
      in_w.close rescue nil
      out_r.close rescue nil
      proc.terminate rescue nil
      proc.wait rescue nil
    end

    private def format_connected_label(info : Protocol::AgentInfo?) : String
      agent_name = info.try(&.name) || @name
      agent_ver = info.try(&.version) || ""
      label = agent_ver.empty? ? agent_name : "#{agent_name} #{agent_ver}"
      "ACP connected: #{label}"
    end

    private def format_handshake_error(ex : Exception, stderr_buf : IO::Memory) : String
      tail = stderr_buf.to_s.strip
      tail.empty? ? (ex.message || "ACP handshake failed") : "#{ex.message} (#{tail[-300..]})"
    end

    # Runs a full ACP session over any `JSON::RPC::Transport`.
    def run_on_transport(
      transport : JSON::RPC::Transport,
      system_prompt : String,
      user_prompt : String,
      work_dir : String,
      mcp_servers : Array(MCPServerConfig) = [] of MCPServerConfig,
      model : String? = nil,
      reasoning_level : String? = nil,
      progress : ProgressCallback? = nil,
      permission_handler : PermissionHandler? = nil,
    ) : RunResult
      tool_events = [] of Tuple(String, String)
      collected = IO::Memory.new

      conn = JSON::RPC::Connection.new(transport)
      conn.handle(Protocol::REQUEST_PERMISSION) do |params|
        if handler = permission_handler
          handler.call(params)
        else
          default_permission_response(params)
        end
      end
      conn.on(Protocol::SESSION_UPDATE) do |params|
        handle_session_update(params.update, collected, tool_events, progress)
      end
      conn.start

      begin
        # 1. initialize
        progress.try(&.call("ACP (#{@name}): initializing…", nil))
        init_res = call_step("initialize") do
          conn.call(Protocol::INITIALIZE, Protocol::InitializeParams.new(@client_info))
        end

        # 1b. authenticate if configured
        authenticate_if_configured(conn, @auth_method)

        # 2. session/new with optional MCP servers attached
        mcp_note = mcp_servers.empty? ? "starting session…" : "starting session with MCP (#{mcp_servers.map(&.name).join(", ")})…"
        progress.try(&.call("ACP (#{@name}): #{mcp_note}", nil))
        entries = mcp_servers.map { |cfg| Protocol::MCPServerEntry.from_config(cfg) }
        sess_res = open_session(conn, init_res, Protocol::SessionNewParams.new(cwd: work_dir, mcp_servers: entries, model: model))

        # 2b. Optional reasoning_level via session/set_config_option
        if level = reasoning_level
          trimmed = level.strip
          if !trimmed.empty? && (config_id = sess_res.thought_level_config_id)
            call_step("session/set_config_option") do
              conn.call(Protocol::SET_CONFIG_OPTION, Protocol::SetConfigOptionParams.new(sess_res.session_id, config_id, trimmed))
            end
          end
        end

        # 3. session/prompt
        progress.try(&.call("ACP (#{@name}): running prompt…", nil))
        full_text = system_prompt.empty? ? user_prompt : "#{system_prompt}\n\n---\n\n#{user_prompt}"
        prompt_params = Protocol::SessionPromptParams.new(
          session_id: sess_res.session_id,
          prompt: [Protocol::PromptContent.text(full_text)]
        )
        call_step("session/prompt") do
          conn.call(Protocol::SESSION_PROMPT, prompt_params)
        end

        RunResult.new(
          agent: @name,
          model: model,
          text: collected.to_s.strip,
          tool_events: tool_events
        )
      ensure
        conn.close
      end
    end

    # Runs a full ACP session over any IO stream pair (directly unit-testable without spawning processes).
    def run_on_streams(
      to_agent : IO,
      from_agent : IO,
      system_prompt : String,
      user_prompt : String,
      work_dir : String,
      mcp_servers : Array(MCPServerConfig) = [] of MCPServerConfig,
      model : String? = nil,
      reasoning_level : String? = nil,
      progress : ProgressCallback? = nil,
      permission_handler : PermissionHandler? = nil,
    ) : RunResult
      transport = JSON::RPC::Transports::Line.new(from_agent, to_agent)
      run_on_transport(
        transport,
        system_prompt: system_prompt,
        user_prompt: user_prompt,
        work_dir: work_dir,
        mcp_servers: mcp_servers,
        model: model,
        reasoning_level: reasoning_level,
        progress: progress,
        permission_handler: permission_handler
      )
    end

    # Opens a persistent `ClientSession` over any `JSON::RPC::Transport` (and runs `initialize` + optional `authenticate`).
    def connect_transport(
      transport : JSON::RPC::Transport,
      *,
      permission_handler : PermissionHandler? = nil,
      fs_handler : FSHandler? = nil,
      terminal_manager : TerminalManager? = nil,
    ) : ClientSession
      session = ClientSession.new(
        transport,
        client_info: @client_info,
        permission_handler: permission_handler,
        fs_handler: fs_handler,
        terminal_manager: terminal_manager
      )
      session.initialize_agent
      if method_id = @auth_method
        trimmed = method_id.strip
        session.authenticate(trimmed) unless trimmed.empty?
      end
      session
    end

    # Spawns the local ACP adapter and returns a persistent, initialized `ClientSession`.
    # Call `session.close` when finished to terminate the subprocess cleanly.
    def connect(
      work_dir : String = Dir.current,
      *,
      permission_handler : PermissionHandler? = nil,
      fs_handler : FSHandler? = nil,
      terminal_manager : TerminalManager? = nil,
    ) : ClientSession
      in_r, in_w = IO.pipe
      out_r, out_w = IO.pipe
      stderr_buf = IO::Memory.new
      proc = spawn_adapter(work_dir, in_r, out_w, stderr_buf)

      session = ClientSession.new(
        JSON::RPC::Transports::Line.new(out_r, in_w),
        client_info: @client_info,
        permission_handler: permission_handler,
        fs_handler: fs_handler,
        terminal_manager: terminal_manager,
        process: proc,
        extra_ios: [in_w, out_r] of IO
      )
      begin
        session.initialize_agent
        if method_id = @auth_method
          trimmed = method_id.strip
          session.authenticate(trimmed) unless trimmed.empty?
        end
        session
      rescue ex
        session.close
        raise ex
      end
    end

    # Spawns the local ACP adapter subprocess, runs the session, and terminates cleanly.
    def run(
      system_prompt : String,
      user_prompt : String,
      work_dir : String,
      mcp_servers : Array(MCPServerConfig) = [] of MCPServerConfig,
      model : String? = nil,
      reasoning_level : String? = nil,
      progress : ProgressCallback? = nil,
      permission_handler : PermissionHandler? = nil,
    ) : RunResult
      progress.try(&.call("Launching local ACP agent (#{@name})…", nil))

      in_r, in_w = IO.pipe
      out_r, out_w = IO.pipe
      stderr_buf = IO::Memory.new

      proc = Process.new(
        command: @command,
        args: @command_args,
        chdir: Dir.exists?(work_dir) ? work_dir : Dir.current,
        input: in_r,
        output: out_w,
        error: stderr_buf
      )
      in_r.close
      out_w.close

      begin
        res = run_on_streams(in_w, out_r, system_prompt, user_prompt, work_dir, mcp_servers, model, reasoning_level, progress, permission_handler)
        in_w.close
        out_r.close
        proc.terminate rescue nil
        proc.wait rescue nil
        res
      rescue ex
        in_w.close rescue nil
        out_r.close rescue nil
        proc.terminate rescue nil
        proc.wait rescue nil
        err_tail = stderr_buf.to_s.strip
        if err_tail.empty?
          raise ex
        else
          raise Error.new("#{ex.message}\nSTDERR:\n#{err_tail[-1500..]}")
        end
      end
    end

    private def authenticate_if_configured(conn : JSON::RPC::Connection, method_id : String?) : Nil
      return unless method_id
      trimmed = method_id.strip
      return if trimmed.empty?

      call_step("authenticate") do
        conn.call(Protocol::AUTHENTICATE, Protocol::AuthenticateParams.new(trimmed))
      end
    end

    private def open_session(
      conn : JSON::RPC::Connection,
      init_res : Protocol::InitializeResult,
      params : Protocol::SessionNewParams,
    ) : Protocol::SessionNewResult
      conn.call(Protocol::SESSION_NEW, params)
    rescue ex : JSON::RPC::RemoteError
      if ex.code == -32000 && (methods = init_res.auth_methods) && !methods.empty?
        ids = methods.map(&.id).join(", ")
        raise Error.new("ACP (#{@name}) session/new failed: #{ex.message} (available authMethods: #{ids})", cause: ex)
      end
      raise Error.new("ACP (#{@name}) session/new failed: #{ex.to_error_object.to_json}", cause: ex)
    rescue ex : JSON::RPC::TransportError
      raise Error.new("ACP (#{@name}) closed connection during session/new: #{ex.message}", cause: ex)
    end

    private def call_step(step : String, &)
      yield
    rescue ex : JSON::RPC::RemoteError
      raise Error.new("ACP (#{@name}) #{step} failed: #{ex.to_error_object.to_json}", cause: ex)
    rescue ex : JSON::RPC::TransportError
      raise Error.new("ACP (#{@name}) closed connection during #{step}: #{ex.message}", cause: ex)
    end

    private def handle_session_update(
      update : Protocol::SessionUpdateData,
      text_sink : IO,
      tool_events : Array(Tuple(String, String)),
      progress : ProgressCallback?,
    ) : Nil
      case update.session_update
      when "agent_message_chunk"
        if txt = update.content.try(&.text)
          text_sink.print(txt)
        end
      when "tool_call"
        title = update.title || update.tool_call_id || "tool"
        status = update.status || "running"
        tool_events << {title, status}
        progress.try(&.call("acp(#{@name}): #{title}", title))
      when "tool_call_update"
        if title = update.title
          status = update.status || "updated"
          progress.try(&.call("acp(#{@name}): #{title} (#{status})", nil))
        end
      end
    end
  end
end
