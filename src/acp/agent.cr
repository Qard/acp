require "./version"
require "./types"
require "./protocol"
require "./session"

module ACP
  # Mixin module for implementing an ACP agent (server side).
  #
  # Include `ACP::Agent` in a class, optionally declare `agent_info`, and implement
  # `#prompt(session, prompt)` to handle incoming turns.
  #
  # ```
  # class EchoAgent
  #   include ACP::Agent
  #
  #   agent_info name: "echo-agent", version: "0.1.0"
  #
  #   def prompt(session : ACP::Session, prompt : Array(ACP::Protocol::PromptContent)) : ACP::StopReason
  #     session.send_text(prompt_text(prompt))
  #     ACP::StopReason::EndTurn
  #   end
  # end
  # ```
  module Agent
    macro included
      macro agent_info(name, version = ACP::VERSION)
        def agent_name : String
          \{{name}}
        end

        def agent_version : String
          \{{version}}
        end
      end
    end

    # Default agent name derived from the class name; override via `agent_info` or method override.
    def agent_name : String
      self.class.name.split("::").last.underscore
    end

    # Default agent version; override via `agent_info` or method override.
    def agent_version : String
      ACP::VERSION
    end

    # Handles `initialize`. Override to customize capabilities or inspect `params`.
    def on_initialize(params : Protocol::InitializeParams) : Protocol::InitializeResult
      methods = auth_methods
      Protocol::InitializeResult.new(
        protocol_version: ACP::PROTOCOL_VERSION,
        agent_info: Protocol::AgentInfo.new(name: agent_name, version: agent_version),
        auth_methods: methods.empty? ? nil : methods
      )
    end

    # Auth methods advertised in `initialize` (`authMethods`).
    def auth_methods : Array(Protocol::AuthMethod)
      [] of Protocol::AuthMethod
    end

    # Handles `authenticate` requests from clients. Raise `JSON::RPC::Error` to reject.
    def on_authenticate(method_id : String) : Nil
    end

    # Lifecycle hook invoked after a new `Session` is created by `session/new`.
    def on_session_new(session : Session) : Nil
    end

    # Models advertised by this agent in `session/new` (`configOptions` and `models`).
    # Override to expose selectable models to ACP clients.
    def available_models : Array(ModelInfo)
      [] of ModelInfo
    end

    # Default model ID for new sessions; falls back to the first `current?` or first model in `#available_models`.
    def default_model : String?
      models = available_models
      models.find(&.current?).try(&.id) || models.first?.try(&.id)
    end

    # Reasoning / `thought_level` choices advertised in `session/new` (`configOptions`).
    def available_thought_levels : Array(ConfigChoice)
      [] of ConfigChoice
    end

    # Default reasoning / `thought_level` for new sessions.
    def default_thought_level : String?
      levels = available_thought_levels
      levels.find(&.current?).try(&.value) || levels.first?.try(&.value)
    end

    # Lifecycle hook invoked when the client calls `session/set_config_option`.
    def on_config_option(session : Session, config_id : String, value : String) : Nil
    end

    # Lifecycle hook invoked when `session/cancel` arrives (`session.cancelled?` is already `true`).
    def on_cancel(session : Session) : Nil
    end

    # Handles a `session/prompt` turn. Use `session` to stream text/tool updates
    # and request permissions, then return a `StopReason` (or wire string).
    abstract def prompt(session : Session, prompt : Array(Protocol::PromptContent)) : StopReason | String

    # Convenience helper that concatenates all text blocks from a `prompt` array.
    def prompt_text(prompt : Array(Protocol::PromptContent)) : String
      prompt.select { |item| item.type == "text" }.map(&.text).join("\n")
    end
  end
end
