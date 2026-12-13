require "json-rpc"
require "./version"
require "./types"

module ACP
  # Strongly-typed JSON-RPC 2.0 wire structures and method contracts for the
  # Agent Client Protocol (ACP).
  module Protocol
    struct EnvVar
      include JSON::Serializable

      getter name : String
      getter value : String

      def initialize(@name : String, @value : String)
      end
    end

    struct MCPServerEntry
      include JSON::Serializable

      getter name : String
      getter command : String
      getter args : Array(String)
      getter env : Array(EnvVar)

      def initialize(@name : String, @command : String, @args : Array(String), @env : Array(EnvVar))
      end

      def self.from_config(config : MCPServerConfig) : self
        env_list = config.env.map { |key, value| EnvVar.new(key, value) }
        new(config.name, config.command, config.args, env_list)
      end
    end

    struct InitializeParams
      include JSON::Serializable

      @[JSON::Field(key: "protocolVersion")]
      getter protocol_version : Int32

      @[JSON::Field(key: "clientCapabilities")]
      getter client_capabilities : Hash(String, JSON::Any)

      @[JSON::Field(key: "clientInfo")]
      getter client_info : ClientInfo

      def initialize(
        @client_info : ClientInfo,
        @protocol_version : Int32 = ACP::PROTOCOL_VERSION,
        @client_capabilities : Hash(String, JSON::Any) = {} of String => JSON::Any,
      )
      end
    end

    struct AgentInfo
      include JSON::Serializable

      getter name : String?
      getter version : String?

      def initialize(@name : String? = nil, @version : String? = nil)
      end
    end

    struct AuthMethod
      include JSON::Serializable

      getter id : String

      @[JSON::Field(emit_null: false)]
      getter name : String?

      @[JSON::Field(emit_null: false)]
      getter description : String?

      def initialize(@id : String, @name : String? = nil, @description : String? = nil)
      end
    end

    struct InitializeResult
      include JSON::Serializable

      @[JSON::Field(key: "protocolVersion")]
      getter protocol_version : Int32?

      @[JSON::Field(key: "agentInfo")]
      getter agent_info : AgentInfo?

      @[JSON::Field(key: "authMethods", emit_null: false)]
      getter auth_methods : Array(AuthMethod)?

      def initialize(
        @protocol_version : Int32? = nil,
        @agent_info : AgentInfo? = nil,
        @auth_methods : Array(AuthMethod)? = nil,
      )
      end
    end

    struct AuthenticateParams
      include JSON::Serializable

      @[JSON::Field(key: "methodId")]
      getter method_id : String

      def initialize(@method_id : String)
      end
    end

    struct AuthenticateResult
      include JSON::Serializable

      def initialize
      end
    end

    struct SessionNewParams
      include JSON::Serializable

      getter cwd : String

      @[JSON::Field(key: "mcpServers")]
      getter mcp_servers : Array(MCPServerEntry)

      @[JSON::Field(emit_null: false)]
      getter model : String?

      def initialize(
        @cwd : String,
        @mcp_servers : Array(MCPServerEntry) = [] of MCPServerEntry,
        model : String? = nil,
      )
        @model = (model && !model.strip.empty?) ? model : nil
      end
    end

    struct SessionModelEntry
      include JSON::Serializable

      @[JSON::Field(key: "modelId")]
      getter model_id : String

      @[JSON::Field(emit_null: false)]
      getter name : String?

      @[JSON::Field(emit_null: false)]
      getter description : String?

      def initialize(@model_id : String, @name : String? = nil, @description : String? = nil)
      end
    end

    struct SessionModelsState
      include JSON::Serializable

      @[JSON::Field(key: "currentModelId", emit_null: false)]
      getter current_model_id : String?

      @[JSON::Field(key: "availableModels")]
      getter available_models : Array(SessionModelEntry) = [] of SessionModelEntry

      def initialize(
        @available_models : Array(SessionModelEntry) = [] of SessionModelEntry,
        @current_model_id : String? = nil,
      )
      end
    end

    struct SessionConfigOption
      include JSON::Serializable

      getter id : String

      @[JSON::Field(emit_null: false)]
      getter name : String?

      @[JSON::Field(emit_null: false)]
      getter category : String?

      @[JSON::Field(emit_null: false)]
      getter type : String?

      @[JSON::Field(key: "currentValue", emit_null: false)]
      getter current_value : String?

      @[JSON::Field(emit_null: false)]
      getter options : Array(JSON::Any)?

      def initialize(
        @id : String,
        @name : String? = nil,
        @category : String? = nil,
        @type : String? = nil,
        @current_value : String? = nil,
        @options : Array(JSON::Any)? = nil,
      )
      end
    end

    struct SessionNewResult
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      @[JSON::Field(emit_null: false)]
      getter models : SessionModelsState?

      @[JSON::Field(key: "configOptions", emit_null: false)]
      getter config_options : Array(SessionConfigOption)?

      def initialize(
        @session_id : String,
        @models : SessionModelsState? = nil,
        @config_options : Array(SessionConfigOption)? = nil,
      )
      end

      # Extracts available models from either ACP `configOptions` (category `"model"`)
      # or the legacy `models.availableModels` field.
      def extract_models : Array(ModelInfo)
        from_config = extract_models_from_config_options
        return from_config unless from_config.empty?
        extract_models_from_legacy_field
      end

      # Returns the `configOptions` ID for the reasoning / `thought_level` selector, if advertised.
      def thought_level_config_id : String?
        find_thought_level_option.try(&.id)
      end

      # Extracts available reasoning / `thought_level` choices from `configOptions`.
      def extract_thought_levels : Array(ConfigChoice)
        opt = find_thought_level_option
        return [] of ConfigChoice unless opt

        raw_choices = opt.options
        return [] of ConfigChoice unless raw_choices

        current = opt.current_value
        result = [] of ConfigChoice
        raw_choices.each do |entry|
          if group_opts = entry["options"]?.try(&.as_a?)
            group_opts.each { |choice| append_config_choice(result, choice, current) }
          else
            append_config_choice(result, entry, current)
          end
        end
        result
      end

      private def find_thought_level_option : SessionConfigOption?
        opts = @config_options
        return nil unless opts

        opts.find { |opt| opt.category == "thought_level" } ||
          opts.find { |opt| opt.id == "thought_level" || opt.id == "reasoning" || opt.id == "reasoning_effort" }
      end

      private def append_config_choice(result : Array(ConfigChoice), choice : JSON::Any, current : String?) : Nil
        val = choice["value"]?.try(&.as_s?)
        return if val.nil? || val.empty?

        result << ConfigChoice.new(
          value: val,
          name: choice["name"]?.try(&.as_s?),
          description: choice["description"]?.try(&.as_s?),
          current: val == current
        )
      end

      private def extract_models_from_config_options : Array(ModelInfo)
        opts = @config_options
        return [] of ModelInfo unless opts

        model_opt = opts.find { |opt| opt.category == "model" } ||
                    opts.find { |opt| opt.id == "model" || opt.id == "models" }
        return [] of ModelInfo unless model_opt

        raw_choices = model_opt.options
        return [] of ModelInfo unless raw_choices

        current = model_opt.current_value
        result = [] of ModelInfo
        raw_choices.each do |entry|
          if group_opts = entry["options"]?.try(&.as_a?)
            group_opts.each { |choice| append_choice(result, choice, current) }
          else
            append_choice(result, entry, current)
          end
        end
        result
      end

      private def append_choice(result : Array(ModelInfo), choice : JSON::Any, current : String?) : Nil
        val = choice["value"]?.try(&.as_s?)
        return if val.nil? || val.empty?

        result << ModelInfo.new(
          id: val,
          name: choice["name"]?.try(&.as_s?),
          description: choice["description"]?.try(&.as_s?),
          current: val == current
        )
      end

      private def extract_models_from_legacy_field : Array(ModelInfo)
        state = @models
        return [] of ModelInfo unless state

        current = state.current_model_id
        state.available_models.map do |entry|
          ModelInfo.new(
            id: entry.model_id,
            name: entry.name,
            description: entry.description,
            current: entry.model_id == current
          )
        end
      end
    end

    struct PromptContent
      include JSON::Serializable

      getter type : String
      getter text : String

      def initialize(@type : String, @text : String)
      end

      def self.text(value : String) : self
        new("text", value)
      end
    end

    struct SessionPromptParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      getter prompt : Array(PromptContent)

      def initialize(@session_id : String, @prompt : Array(PromptContent))
      end
    end

    struct SessionPromptResult
      include JSON::Serializable

      @[JSON::Field(key: "stopReason")]
      getter stop_reason : String?

      def initialize(@stop_reason : String? = nil)
      end
    end

    struct PermissionOption
      include JSON::Serializable

      @[JSON::Field(key: "optionId")]
      getter option_id : String

      getter kind : String?

      def initialize(@option_id : String, @kind : String? = nil)
      end
    end

    struct PermissionRequestParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String?

      getter options : Array(PermissionOption) = [] of PermissionOption

      def initialize(@options : Array(PermissionOption) = [] of PermissionOption, @session_id : String? = nil)
      end
    end

    struct PermissionOutcome
      include JSON::Serializable

      getter outcome : String

      @[JSON::Field(key: "optionId", emit_null: false)]
      getter option_id : String?

      def initialize(@outcome : String, @option_id : String? = nil)
      end

      def self.selected(option_id : String) : self
        new("selected", option_id)
      end

      def self.cancelled : self
        new("cancelled")
      end
    end

    struct PermissionResponseResult
      include JSON::Serializable

      getter outcome : PermissionOutcome

      def initialize(@outcome : PermissionOutcome)
      end

      def selected? : Bool
        @outcome.outcome == "selected"
      end

      def selected?(option_id : String) : Bool
        selected? && @outcome.option_id == option_id
      end

      def cancelled? : Bool
        @outcome.outcome == "cancelled"
      end

      def option_id : String?
        @outcome.option_id
      end
    end

    struct SessionUpdateContent
      include JSON::Serializable

      getter type : String?
      getter text : String?

      def initialize(@type : String? = nil, @text : String? = nil)
      end
    end

    struct SessionUpdateData
      include JSON::Serializable

      @[JSON::Field(key: "sessionUpdate")]
      getter session_update : String

      getter content : SessionUpdateContent?
      getter title : String?

      @[JSON::Field(key: "toolCallId")]
      getter tool_call_id : String?

      getter status : String?

      def initialize(
        @session_update : String,
        @content : SessionUpdateContent? = nil,
        @title : String? = nil,
        @tool_call_id : String? = nil,
        @status : String? = nil,
      )
      end
    end

    struct SessionUpdateParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String?

      getter update : SessionUpdateData

      def initialize(@update : SessionUpdateData, @session_id : String? = nil)
      end
    end

    struct SessionCancelParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      def initialize(@session_id : String)
      end
    end

    struct SetConfigOptionParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      @[JSON::Field(key: "configId")]
      getter config_id : String

      getter value : String

      def initialize(@session_id : String, @config_id : String, @value : String)
      end
    end

    struct SetConfigOptionResult
      include JSON::Serializable

      @[JSON::Field(key: "configOptions", emit_null: false)]
      getter config_options : Array(SessionConfigOption)?

      def initialize(@config_options : Array(SessionConfigOption)? = nil)
      end
    end

    # Client -> Agent methods & notifications
    INITIALIZE        = JSON::RPC::Method(InitializeParams, InitializeResult).new("initialize")
    AUTHENTICATE      = JSON::RPC::Method(AuthenticateParams, AuthenticateResult).new("authenticate")
    SESSION_NEW       = JSON::RPC::Method(SessionNewParams, SessionNewResult).new("session/new")
    SESSION_PROMPT    = JSON::RPC::Method(SessionPromptParams, SessionPromptResult).new("session/prompt")
    SET_CONFIG_OPTION = JSON::RPC::Method(SetConfigOptionParams, SetConfigOptionResult).new("session/set_config_option")
    SESSION_CANCEL    = JSON::RPC::NotificationSpec(SessionCancelParams).new("session/cancel")

    # Agent -> Client reverse request & streaming notification
    REQUEST_PERMISSION = JSON::RPC::Method(PermissionRequestParams, PermissionResponseResult).new("session/request_permission")
    SESSION_UPDATE     = JSON::RPC::NotificationSpec(SessionUpdateParams).new("session/update")
  end
end
