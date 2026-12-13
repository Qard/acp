require "mutex"
require "json-rpc"
require "./version"
require "./types"
require "./protocol"
require "./session"
require "./agent"

module ACP
  # Agent Client Protocol (ACP) JSON-RPC 2.0 server hosting an `ACP::Agent`.
  #
  # Backed by `JSON::RPC::Connection` so the agent can stream `session/update`
  # notifications and issue reverse `session/request_permission`, `fs/*`, and
  # `terminal/*` requests while handling `session/prompt`.
  class Server
    getter agent : Agent

    @next_session_id = Atomic(Int64).new(0_i64)

    def initialize(@agent : Agent)
    end

    # Serves ACP JSON-RPC 2.0 traffic over any `JSON::RPC::Transport` until EOF or close.
    def serve(transport : JSON::RPC::Transport) : Nil
      conn = JSON::RPC::Connection.new(transport)
      sessions = Hash(String, Session).new
      sessions_mutex = Mutex.new

      register_lifecycle_handlers(conn, sessions, sessions_mutex)
      register_session_handlers(conn, sessions, sessions_mutex)

      conn.run
    ensure
      transport.close
    end

    # Serves ACP JSON-RPC 2.0 traffic over newline-delimited `IO` streams (defaults to stdio).
    def run_stdio(input : IO = STDIN, output : IO = STDOUT) : Nil
      serve(JSON::RPC::Transports::Line.new(input, output))
    end

    private def register_lifecycle_handlers(
      conn : JSON::RPC::Connection,
      sessions : Hash(String, Session),
      sessions_mutex : Mutex,
    ) : Nil
      conn.handle(Protocol::INITIALIZE) { |params| @agent.on_initialize(params) }

      conn.handle(Protocol::AUTHENTICATE) do |params|
        @agent.on_authenticate(params.method_id)
        Protocol::AuthenticateResult.new
      end

      conn.handle(Protocol::SESSION_NEW) do |params|
        session_id = next_session_id
        session = create_session(session_id, params.cwd, conn, params.mcp_servers, params.model)
        sessions_mutex.synchronize { sessions[session_id] = session }
        @agent.on_session_new(session)
        build_session_new_result(session)
      end

      conn.handle(Protocol::SESSION_LOAD) do |params|
        session = sessions_mutex.synchronize { sessions[params.session_id]? }
        unless session
          session = create_session(params.session_id, params.cwd, conn, params.mcp_servers, nil)
          sessions_mutex.synchronize { sessions[params.session_id] = session }
        end
        @agent.on_session_load(session)
        Protocol::SessionLoadResult.new(
          models: build_legacy_models(session.model),
          modes: build_modes_state(session.mode),
          config_options: build_config_options(session.model, session.reasoning_level)
        )
      end

      conn.handle(Protocol::SESSION_LIST) do |params|
        snapshot = sessions_mutex.synchronize { sessions.values }
        @agent.on_session_list(params, snapshot)
      end
    end

    private def register_session_handlers(
      conn : JSON::RPC::Connection,
      sessions : Hash(String, Session),
      sessions_mutex : Mutex,
    ) : Nil
      conn.handle(Protocol::SESSION_PROMPT) do |params|
        session = fetch_session(sessions, sessions_mutex, params.session_id)
        session.reset_cancellation
        outcome = @agent.prompt(session, params.prompt)
        stop_reason = outcome.is_a?(StopReason) ? outcome.to_wire : outcome
        Protocol::SessionPromptResult.new(stop_reason: stop_reason)
      end

      conn.handle(Protocol::SESSION_SET_MODE) do |params|
        session = fetch_session(sessions, sessions_mutex, params.session_id)
        session.mode = params.mode_id
        @agent.on_set_mode(session, params.mode_id)
        Protocol::SessionSetModeResult.new
      end

      conn.handle(Protocol::SET_CONFIG_OPTION) do |params|
        session = fetch_session(sessions, sessions_mutex, params.session_id)
        if params.config_id == "thought_level" || params.config_id == "reasoning" || params.config_id == "reasoning_effort"
          session.reasoning_level = params.value
        end
        @agent.on_config_option(session, params.config_id, params.value)
        Protocol::SetConfigOptionResult.new(config_options: build_config_options(session.model, session.reasoning_level))
      end

      conn.handle(Protocol::SESSION_RESUME) do |params|
        session = fetch_session(sessions, sessions_mutex, params.session_id)
        @agent.on_session_resume(session)
        Protocol::SessionResumeResult.new(
          models: build_legacy_models(session.model),
          modes: build_modes_state(session.mode),
          config_options: build_config_options(session.model, session.reasoning_level)
        )
      end

      conn.handle(Protocol::SESSION_FORK) do |params|
        source = fetch_session(sessions, sessions_mutex, params.session_id)
        forked_id = next_session_id
        forked = Session.new(
          id: forked_id,
          cwd: params.cwd,
          connection: conn,
          mcp_servers: params.mcp_servers.empty? ? source.mcp_servers : params.mcp_servers,
          model: source.model,
          mode: source.mode,
          reasoning_level: source.reasoning_level
        )
        sessions_mutex.synchronize { sessions[forked_id] = forked }
        @agent.on_session_fork(source, forked)
        Protocol::SessionForkResult.new(
          session_id: forked_id,
          models: build_legacy_models(forked.model),
          modes: build_modes_state(forked.mode),
          config_options: build_config_options(forked.model, forked.reasoning_level)
        )
      end

      conn.handle(Protocol::SESSION_CLOSE) do |params|
        if session = sessions_mutex.synchronize { sessions.delete(params.session_id) }
          @agent.on_session_close(session)
        end
        Protocol::SessionCloseResult.new
      end

      conn.on(Protocol::SESSION_CANCEL) do |params|
        if session = sessions_mutex.synchronize { sessions[params.session_id]? }
          session.cancel
          @agent.on_cancel(session)
        end
      end
    end

    private def next_session_id : String
      "sess-#{@next_session_id.add(1_i64) + 1_i64}"
    end

    private def create_session(
      session_id : String,
      cwd : String,
      conn : JSON::RPC::Connection,
      mcp_servers : Array(Protocol::MCPServerEntry),
      requested_model : String?,
    ) : Session
      Session.new(
        id: session_id,
        cwd: cwd,
        connection: conn,
        mcp_servers: mcp_servers,
        model: requested_model || @agent.default_model,
        mode: @agent.default_mode,
        reasoning_level: @agent.default_thought_level
      )
    end

    private def fetch_session(
      sessions : Hash(String, Session),
      sessions_mutex : Mutex,
      session_id : String,
    ) : Session
      sessions_mutex.synchronize { sessions[session_id]? } ||
        raise JSON::RPC::InvalidParamsError.new("Unknown ACP session: #{session_id}")
    end

    private def build_session_new_result(session : Session) : Protocol::SessionNewResult
      Protocol::SessionNewResult.new(
        session_id: session.id,
        models: build_legacy_models(session.model),
        config_options: build_config_options(session.model, session.reasoning_level),
        modes: build_modes_state(session.mode)
      )
    end

    private def build_legacy_models(active_model : String?) : Protocol::SessionModelsState?
      models = @agent.available_models
      return nil if models.empty?

      legacy_entries = models.map do |info|
        Protocol::SessionModelEntry.new(model_id: info.id, name: info.name, description: info.description)
      end
      Protocol::SessionModelsState.new(
        available_models: legacy_entries,
        current_model_id: active_model || @agent.default_model
      )
    end

    private def build_modes_state(active_mode : String?) : Protocol::SessionModesState?
      modes = @agent.available_modes
      return nil if modes.empty?

      entries = modes.map do |info|
        Protocol::SessionModeEntry.new(id: info.id, name: info.name, description: info.description)
      end
      Protocol::SessionModesState.new(
        available_modes: entries,
        current_mode_id: active_mode || @agent.default_mode
      )
    end

    private def build_config_options(
      active_model : String?,
      active_level : String?,
    ) : Array(Protocol::SessionConfigOption)?
      opts = [] of Protocol::SessionConfigOption

      models = @agent.available_models
      unless models.empty?
        choice_nodes = models.map do |info|
          obj = {"value" => JSON::Any.new(info.id), "name" => JSON::Any.new(info.name)}
          if desc = info.description
            obj["description"] = JSON::Any.new(desc)
          end
          JSON::Any.new(obj)
        end
        opts << Protocol::SessionConfigOption.new(
          id: "model",
          name: "Model",
          category: "model",
          type: "select",
          current_value: active_model || @agent.default_model,
          options: choice_nodes
        )
      end

      levels = @agent.available_thought_levels
      unless levels.empty?
        level_nodes = levels.map do |choice|
          obj = {"value" => JSON::Any.new(choice.value), "name" => JSON::Any.new(choice.name)}
          if desc = choice.description
            obj["description"] = JSON::Any.new(desc)
          end
          JSON::Any.new(obj)
        end
        opts << Protocol::SessionConfigOption.new(
          id: "thought_level",
          name: "Reasoning",
          category: "thought_level",
          type: "select",
          current_value: active_level || @agent.default_thought_level,
          options: level_nodes
        )
      end

      opts.empty? ? nil : opts
    end
  end
end
