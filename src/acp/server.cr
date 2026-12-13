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
  # notifications and issue reverse `session/request_permission` requests while
  # handling `session/prompt`.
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

      conn.handle(Protocol::INITIALIZE) do |params|
        @agent.on_initialize(params)
      end

      conn.handle(Protocol::AUTHENTICATE) do |params|
        @agent.on_authenticate(params.method_id)
        Protocol::AuthenticateResult.new
      end

      conn.handle(Protocol::SESSION_NEW) do |params|
        session_id = "sess-#{@next_session_id.add(1_i64) + 1_i64}"
        active_model = params.model || @agent.default_model
        active_level = @agent.default_thought_level
        session = Session.new(
          id: session_id,
          cwd: params.cwd,
          connection: conn,
          mcp_servers: params.mcp_servers,
          model: active_model,
          reasoning_level: active_level
        )
        sessions_mutex.synchronize { sessions[session_id] = session }
        @agent.on_session_new(session)
        build_session_new_result(session_id, active_model, active_level)
      end

      conn.handle(Protocol::SET_CONFIG_OPTION) do |params|
        session = sessions_mutex.synchronize { sessions[params.session_id]? }
        unless session
          raise JSON::RPC::InvalidParamsError.new("Unknown ACP session: #{params.session_id}")
        end

        if params.config_id == "thought_level" || params.config_id == "reasoning" || params.config_id == "reasoning_effort"
          session.reasoning_level = params.value
        end
        @agent.on_config_option(session, params.config_id, params.value)
        Protocol::SetConfigOptionResult.new(config_options: build_config_options(session.model, session.reasoning_level))
      end

      conn.handle(Protocol::SESSION_PROMPT) do |params|
        session = sessions_mutex.synchronize { sessions[params.session_id]? }
        unless session
          raise JSON::RPC::InvalidParamsError.new("Unknown ACP session: #{params.session_id}")
        end

        session.reset_cancellation
        outcome = @agent.prompt(session, params.prompt)
        stop_reason = outcome.is_a?(StopReason) ? outcome.to_wire : outcome
        Protocol::SessionPromptResult.new(stop_reason: stop_reason)
      end

      conn.on(Protocol::SESSION_CANCEL) do |params|
        if session = sessions_mutex.synchronize { sessions[params.session_id]? }
          session.cancel
          @agent.on_cancel(session)
        end
      end

      conn.run
    ensure
      transport.close
    end

    # Serves ACP JSON-RPC 2.0 traffic over newline-delimited `IO` streams (defaults to stdio).
    def run_stdio(input : IO = STDIN, output : IO = STDOUT) : Nil
      serve(JSON::RPC::Transports::Line.new(input, output))
    end

    private def build_session_new_result(
      session_id : String,
      active_model : String?,
      active_level : String?,
    ) : Protocol::SessionNewResult
      models = @agent.available_models
      legacy_state = if models.empty?
                       nil
                     else
                       current = active_model || @agent.default_model
                       legacy_entries = models.map do |info|
                         Protocol::SessionModelEntry.new(model_id: info.id, name: info.name, description: info.description)
                       end
                       Protocol::SessionModelsState.new(available_models: legacy_entries, current_model_id: current)
                     end

      config_opts = build_config_options(active_model, active_level)
      Protocol::SessionNewResult.new(
        session_id: session_id,
        models: legacy_state,
        config_options: config_opts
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
