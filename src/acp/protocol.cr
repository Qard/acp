require "json-rpc"
require "./version"
require "./types"

module ACP
  # Strongly-typed JSON-RPC 2.0 wire structures and method contracts for the
  # Agent Client Protocol (ACP v1).
  module Protocol
    struct EnvVar
      include JSON::Serializable

      getter name : String
      getter value : String

      def initialize(@name : String, @value : String)
      end
    end

    struct HTTPHeader
      include JSON::Serializable

      getter name : String
      getter value : String

      def initialize(@name : String, @value : String)
      end
    end

    struct MCPServerEntry
      include JSON::Serializable

      getter name : String

      @[JSON::Field(emit_null: false)]
      getter type : String?

      @[JSON::Field(emit_null: false)]
      getter command : String?

      @[JSON::Field(emit_null: false)]
      getter args : Array(String)?

      @[JSON::Field(emit_null: false)]
      getter env : Array(EnvVar)?

      @[JSON::Field(emit_null: false)]
      getter url : String?

      @[JSON::Field(emit_null: false)]
      getter headers : Array(HTTPHeader)?

      def initialize(
        @name : String,
        @command : String? = nil,
        @args : Array(String)? = nil,
        @env : Array(EnvVar)? = nil,
        @type : String? = nil,
        @url : String? = nil,
        @headers : Array(HTTPHeader)? = nil,
      )
      end

      def self.from_config(config : MCPServerConfig) : self
        if url = config.url
          hdrs = config.headers.map { |key, value| HTTPHeader.new(key, value) }
          new(
            name: config.name,
            type: config.type || "http",
            url: url,
            headers: hdrs
          )
        else
          env_list = config.env.map { |key, value| EnvVar.new(key, value) }
          new(
            name: config.name,
            command: config.command,
            args: config.args,
            env: env_list
          )
        end
      end
    end

    # --- Capabilities ---

    struct FSCapabilities
      include JSON::Serializable

      @[JSON::Field(key: "readTextFile")]
      getter? read_text_file : Bool = false

      @[JSON::Field(key: "writeTextFile")]
      getter? write_text_file : Bool = false

      def initialize(@read_text_file : Bool = false, @write_text_file : Bool = false)
      end
    end

    struct ClientCapabilities
      include JSON::Serializable

      @[JSON::Field(emit_null: false)]
      getter fs : FSCapabilities?

      @[JSON::Field(emit_null: false)]
      getter? terminal : Bool?

      def initialize(@fs : FSCapabilities? = nil, @terminal : Bool? = nil)
      end
    end

    struct PromptCapabilities
      include JSON::Serializable

      @[JSON::Field(emit_null: false)]
      getter? image : Bool?

      @[JSON::Field(emit_null: false)]
      getter? audio : Bool?

      @[JSON::Field(key: "embeddedContext", emit_null: false)]
      getter? embedded_context : Bool?

      def initialize(@image : Bool? = nil, @audio : Bool? = nil, @embedded_context : Bool? = nil)
      end
    end

    struct MCPCapabilities
      include JSON::Serializable

      @[JSON::Field(emit_null: false)]
      getter? http : Bool?

      @[JSON::Field(emit_null: false)]
      getter? sse : Bool?

      def initialize(@http : Bool? = nil, @sse : Bool? = nil)
      end
    end

    struct SessionCapabilities
      include JSON::Serializable

      @[JSON::Field(emit_null: false)]
      getter list : JSON::Any?

      @[JSON::Field(emit_null: false)]
      getter resume : JSON::Any?

      @[JSON::Field(emit_null: false)]
      getter fork : JSON::Any?

      @[JSON::Field(emit_null: false)]
      getter close : JSON::Any?

      def initialize(
        @list : JSON::Any? = nil,
        @resume : JSON::Any? = nil,
        @fork : JSON::Any? = nil,
        @close : JSON::Any? = nil,
      )
      end

      def list? : Bool
        !@list.nil?
      end

      def resume? : Bool
        !@resume.nil?
      end

      def fork? : Bool
        !@fork.nil?
      end

      def close? : Bool
        !@close.nil?
      end
    end

    struct AgentCapabilities
      include JSON::Serializable

      @[JSON::Field(key: "loadSession", emit_null: false)]
      getter? load_session : Bool?

      @[JSON::Field(key: "promptCapabilities", emit_null: false)]
      getter prompt_capabilities : PromptCapabilities?

      @[JSON::Field(key: "mcpCapabilities", emit_null: false)]
      getter mcp_capabilities : MCPCapabilities?

      @[JSON::Field(key: "sessionCapabilities", emit_null: false)]
      getter session_capabilities : SessionCapabilities?

      def initialize(
        @load_session : Bool? = nil,
        @prompt_capabilities : PromptCapabilities? = nil,
        @mcp_capabilities : MCPCapabilities? = nil,
        @session_capabilities : SessionCapabilities? = nil,
      )
      end
    end

    # --- Initialize & Auth ---

    struct InitializeParams
      include JSON::Serializable

      @[JSON::Field(key: "protocolVersion")]
      getter protocol_version : Int32

      @[JSON::Field(key: "clientCapabilities")]
      getter client_capabilities : ClientCapabilities

      @[JSON::Field(key: "clientInfo")]
      getter client_info : ClientInfo

      def initialize(
        @client_info : ClientInfo,
        @protocol_version : Int32 = ACP::PROTOCOL_VERSION,
        @client_capabilities : ClientCapabilities = ClientCapabilities.new,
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

      @[JSON::Field(key: "agentCapabilities", emit_null: false)]
      getter agent_capabilities : AgentCapabilities?

      @[JSON::Field(key: "agentInfo", emit_null: false)]
      getter agent_info : AgentInfo?

      @[JSON::Field(key: "authMethods", emit_null: false)]
      getter auth_methods : Array(AuthMethod)?

      def initialize(
        @protocol_version : Int32? = nil,
        @agent_info : AgentInfo? = nil,
        @auth_methods : Array(AuthMethod)? = nil,
        @agent_capabilities : AgentCapabilities? = nil,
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

    # --- Session Models, Modes, and Config Options ---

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

    struct SessionModeEntry
      include JSON::Serializable

      getter id : String
      getter name : String

      @[JSON::Field(emit_null: false)]
      getter description : String?

      def initialize(@id : String, @name : String = @id, @description : String? = nil)
      end
    end

    struct SessionModesState
      include JSON::Serializable

      @[JSON::Field(key: "currentModeId", emit_null: false)]
      getter current_mode_id : String?

      @[JSON::Field(key: "availableModes")]
      getter available_modes : Array(SessionModeEntry) = [] of SessionModeEntry

      def initialize(
        @available_modes : Array(SessionModeEntry) = [] of SessionModeEntry,
        @current_mode_id : String? = nil,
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

    # Shared helper module for extracting models, modes, and thought levels from session responses.
    module SessionStateExtractors
      def extract_models : Array(ModelInfo)
        from_config = extract_models_from_config_options
        return from_config unless from_config.empty?
        extract_models_from_legacy_field
      end

      def extract_modes : Array(ModeInfo)
        state = @modes
        return [] of ModeInfo unless state

        current = state.current_mode_id
        state.available_modes.map do |entry|
          ModeInfo.new(
            id: entry.id,
            name: entry.name,
            description: entry.description,
            current: entry.id == current
          )
        end
      end

      def thought_level_config_id : String?
        find_thought_level_option.try(&.id)
      end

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
        return unless opts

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
            group_opts.each { |choice| append_model_choice(result, choice, current) }
          else
            append_model_choice(result, entry, current)
          end
        end
        result
      end

      private def append_model_choice(result : Array(ModelInfo), choice : JSON::Any, current : String?) : Nil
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

    # --- Session Lifecycle ---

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

    struct SessionNewResult
      include JSON::Serializable
      include SessionStateExtractors

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      @[JSON::Field(emit_null: false)]
      getter models : SessionModelsState?

      @[JSON::Field(emit_null: false)]
      getter modes : SessionModesState?

      @[JSON::Field(key: "configOptions", emit_null: false)]
      getter config_options : Array(SessionConfigOption)?

      def initialize(
        @session_id : String,
        @models : SessionModelsState? = nil,
        @config_options : Array(SessionConfigOption)? = nil,
        @modes : SessionModesState? = nil,
      )
      end
    end

    struct SessionLoadParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      getter cwd : String

      @[JSON::Field(key: "mcpServers")]
      getter mcp_servers : Array(MCPServerEntry) = [] of MCPServerEntry

      def initialize(
        @session_id : String,
        @cwd : String,
        @mcp_servers : Array(MCPServerEntry) = [] of MCPServerEntry,
      )
      end
    end

    struct SessionLoadResult
      include JSON::Serializable
      include SessionStateExtractors

      @[JSON::Field(emit_null: false)]
      getter models : SessionModelsState?

      @[JSON::Field(emit_null: false)]
      getter modes : SessionModesState?

      @[JSON::Field(key: "configOptions", emit_null: false)]
      getter config_options : Array(SessionConfigOption)?

      def initialize(
        @models : SessionModelsState? = nil,
        @modes : SessionModesState? = nil,
        @config_options : Array(SessionConfigOption)? = nil,
      )
      end
    end

    struct SessionSetModeParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      @[JSON::Field(key: "modeId")]
      getter mode_id : String

      def initialize(@session_id : String, @mode_id : String)
      end
    end

    struct SessionSetModeResult
      include JSON::Serializable

      def initialize
      end
    end

    struct SessionListParams
      include JSON::Serializable

      @[JSON::Field(emit_null: false)]
      getter cwd : String?

      @[JSON::Field(emit_null: false)]
      getter cursor : String?

      def initialize(@cwd : String? = nil, @cursor : String? = nil)
      end
    end

    struct SessionSummary
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      getter cwd : String

      @[JSON::Field(emit_null: false)]
      getter title : String?

      @[JSON::Field(key: "updatedAt", emit_null: false)]
      getter updated_at : String?

      def initialize(
        @session_id : String,
        @cwd : String,
        @title : String? = nil,
        @updated_at : String? = nil,
      )
      end
    end

    struct SessionListResult
      include JSON::Serializable

      getter sessions : Array(SessionSummary) = [] of SessionSummary

      @[JSON::Field(key: "nextCursor", emit_null: false)]
      getter next_cursor : String?

      def initialize(@sessions : Array(SessionSummary) = [] of SessionSummary, @next_cursor : String? = nil)
      end
    end

    struct SessionResumeParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      getter cwd : String

      @[JSON::Field(key: "mcpServers")]
      getter mcp_servers : Array(MCPServerEntry) = [] of MCPServerEntry

      def initialize(
        @session_id : String,
        @cwd : String,
        @mcp_servers : Array(MCPServerEntry) = [] of MCPServerEntry,
      )
      end
    end

    struct SessionResumeResult
      include JSON::Serializable
      include SessionStateExtractors

      @[JSON::Field(emit_null: false)]
      getter models : SessionModelsState?

      @[JSON::Field(emit_null: false)]
      getter modes : SessionModesState?

      @[JSON::Field(key: "configOptions", emit_null: false)]
      getter config_options : Array(SessionConfigOption)?

      def initialize(
        @models : SessionModelsState? = nil,
        @modes : SessionModesState? = nil,
        @config_options : Array(SessionConfigOption)? = nil,
      )
      end
    end

    struct SessionForkParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      getter cwd : String

      @[JSON::Field(key: "mcpServers")]
      getter mcp_servers : Array(MCPServerEntry) = [] of MCPServerEntry

      def initialize(
        @session_id : String,
        @cwd : String,
        @mcp_servers : Array(MCPServerEntry) = [] of MCPServerEntry,
      )
      end
    end

    struct SessionForkResult
      include JSON::Serializable
      include SessionStateExtractors

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      @[JSON::Field(emit_null: false)]
      getter models : SessionModelsState?

      @[JSON::Field(emit_null: false)]
      getter modes : SessionModesState?

      @[JSON::Field(key: "configOptions", emit_null: false)]
      getter config_options : Array(SessionConfigOption)?

      def initialize(
        @session_id : String,
        @models : SessionModelsState? = nil,
        @modes : SessionModesState? = nil,
        @config_options : Array(SessionConfigOption)? = nil,
      )
      end
    end

    struct SessionCloseParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      def initialize(@session_id : String)
      end
    end

    struct SessionCloseResult
      include JSON::Serializable

      def initialize
      end
    end

    # --- Content Blocks & Prompts ---

    struct EmbeddedResource
      include JSON::Serializable

      getter uri : String

      @[JSON::Field(key: "mimeType", emit_null: false)]
      getter mime_type : String?

      @[JSON::Field(emit_null: false)]
      getter text : String?

      @[JSON::Field(emit_null: false)]
      getter blob : String?

      def initialize(
        @uri : String,
        @text : String? = nil,
        @mime_type : String? = nil,
        @blob : String? = nil,
      )
      end
    end

    struct PromptContent
      include JSON::Serializable

      getter type : String

      @[JSON::Field(emit_null: false)]
      getter text : String?

      @[JSON::Field(emit_null: false)]
      getter data : String?

      @[JSON::Field(key: "mimeType", emit_null: false)]
      getter mime_type : String?

      @[JSON::Field(emit_null: false)]
      getter uri : String?

      @[JSON::Field(emit_null: false)]
      getter name : String?

      @[JSON::Field(emit_null: false)]
      getter description : String?

      @[JSON::Field(emit_null: false)]
      getter resource : EmbeddedResource?

      def initialize(
        @type : String,
        @text : String? = nil,
        @data : String? = nil,
        @mime_type : String? = nil,
        @uri : String? = nil,
        @name : String? = nil,
        @description : String? = nil,
        @resource : EmbeddedResource? = nil,
      )
      end

      def self.text(value : String) : self
        new(type: "text", text: value)
      end

      def self.image(data : String, mime_type : String = "image/png") : self
        new(type: "image", data: data, mime_type: mime_type)
      end

      def self.audio(data : String, mime_type : String = "audio/wav") : self
        new(type: "audio", data: data, mime_type: mime_type)
      end

      def self.resource_link(
        uri : String,
        name : String,
        mime_type : String? = nil,
        description : String? = nil,
      ) : self
        new(type: "resource_link", uri: uri, name: name, mime_type: mime_type, description: description)
      end

      def self.resource(uri : String, text : String, mime_type : String? = nil) : self
        new(type: "resource", resource: EmbeddedResource.new(uri: uri, text: text, mime_type: mime_type))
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

    # --- Permissions ---

    struct PermissionOption
      include JSON::Serializable

      @[JSON::Field(key: "optionId")]
      getter option_id : String

      getter kind : String?

      @[JSON::Field(emit_null: false)]
      getter name : String?

      def initialize(@option_id : String, @kind : String? = nil, @name : String? = nil)
      end
    end

    struct PermissionRequestParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String?

      getter options : Array(PermissionOption) = [] of PermissionOption

      # Older adapters sometimes omit this field. Its absence is not consent.
      @[JSON::Field(key: "toolCall", emit_null: false)]
      getter tool_call : ToolCallUpdate?

      def initialize(@options : Array(PermissionOption) = [] of PermissionOption, @session_id : String? = nil, @tool_call : ToolCallUpdate? = nil)
      end

      # A client with no permission policy never grants access or persists a choice.
      def reject : PermissionResponseResult
        option = @options.find { |opt| opt.kind == "reject_once" }
        outcome = if option && @options.count { |opt| opt.option_id == option.option_id } == 1
                    PermissionOutcome.selected(option.option_id)
                  else
                    PermissionOutcome.cancelled
                  end
        PermissionResponseResult.new(outcome)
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

    # --- Session Updates ---

    struct SessionUpdateContent
      include JSON::Serializable
      include JSON::Serializable::Unmapped

      getter type : String?
      getter text : String?

      @[JSON::Field(emit_null: false)]
      getter data : String?

      @[JSON::Field(key: "mimeType", emit_null: false)]
      getter mime_type : String?

      def initialize(
        @type : String? = nil,
        @text : String? = nil,
        @data : String? = nil,
        @mime_type : String? = nil,
      )
      end
    end

    struct PlanEntry
      include JSON::Serializable

      getter content : String
      getter priority : String
      getter status : String

      def initialize(@content : String, @priority : String = "medium", @status : String = "pending")
      end
    end

    struct AvailableCommand
      include JSON::Serializable

      getter name : String
      getter description : String

      @[JSON::Field(emit_null: false)]
      getter input : JSON::Any?

      def initialize(@name : String, @description : String, @input : JSON::Any? = nil)
      end
    end

    struct ToolCallLocation
      include JSON::Serializable

      getter path : String

      @[JSON::Field(emit_null: false)]
      getter line : Int32?

      def initialize(@path : String, @line : Int32? = nil)
      end
    end

    # Tool calls carry an array of results. Preserve extension and resource
    # fields even when this client does not render that kind of content.
    struct ToolCallContent
      include JSON::Serializable
      include JSON::Serializable::Unmapped

      getter type : String
      getter content : SessionUpdateContent?
      getter path : String?
      @[JSON::Field(key: "oldText")]
      getter old_text : String?
      @[JSON::Field(key: "newText")]
      getter new_text : String?
      @[JSON::Field(key: "terminalId")]
      getter terminal_id : String?

      def initialize(@type : String, @content : SessionUpdateContent? = nil,
                     @path : String? = nil, @old_text : String? = nil,
                     @new_text : String? = nil, @terminal_id : String? = nil)
      end
    end

    # Permission requests may reference a previous tool call by ID alone.
    struct ToolCallUpdate
      include JSON::Serializable
      include JSON::Serializable::Unmapped

      @[JSON::Field(key: "toolCallId")]
      getter tool_call_id : String
      getter title : String?
      getter name : String?
      getter kind : String?
      getter status : String?
      getter content : Array(ToolCallContent)?
      getter locations : Array(ToolCallLocation)?
      @[JSON::Field(key: "rawInput")]
      getter raw_input : JSON::Any?
      @[JSON::Field(key: "rawOutput")]
      getter raw_output : JSON::Any?

      def initialize(@tool_call_id : String, @title : String? = nil, @name : String? = nil,
                     @kind : String? = nil, @status : String? = nil,
                     @content : Array(ToolCallContent)? = nil, @locations : Array(ToolCallLocation)? = nil,
                     @raw_input : JSON::Any? = nil, @raw_output : JSON::Any? = nil)
      end
    end

    struct SessionUpdateData
      include JSON::Serializable

      @[JSON::Field(key: "sessionUpdate")]
      getter session_update : String

      @[JSON::Field(key: "content", emit_null: false)]
      @payload : (SessionUpdateContent | Array(ToolCallContent))?

      def content : SessionUpdateContent?
        @payload.as?(SessionUpdateContent)
      end

      def tool_content : Array(ToolCallContent)?
        @payload.as?(Array(ToolCallContent))
      end

      getter name : String?

      @[JSON::Field(emit_null: false)]
      getter title : String?

      @[JSON::Field(key: "toolCallId", emit_null: false)]
      getter tool_call_id : String?

      @[JSON::Field(emit_null: false)]
      getter kind : String?

      @[JSON::Field(emit_null: false)]
      getter status : String?

      @[JSON::Field(key: "rawInput", emit_null: false)]
      getter raw_input : JSON::Any?

      @[JSON::Field(key: "rawOutput", emit_null: false)]
      getter raw_output : JSON::Any?

      @[JSON::Field(emit_null: false)]
      getter locations : Array(ToolCallLocation)?

      @[JSON::Field(emit_null: false)]
      getter entries : Array(PlanEntry)?

      @[JSON::Field(key: "availableCommands", emit_null: false)]
      getter available_commands : Array(AvailableCommand)?

      @[JSON::Field(key: "currentModeId", emit_null: false)]
      getter current_mode_id : String?

      @[JSON::Field(key: "configOptions", emit_null: false)]
      getter config_options : Array(SessionConfigOption)?

      def initialize(
        @session_update : String,
        content : (SessionUpdateContent | Array(ToolCallContent))? = nil,
        @title : String? = nil,
        @tool_call_id : String? = nil,
        @status : String? = nil,
        @kind : String? = nil,
        @raw_input : JSON::Any? = nil,
        @raw_output : JSON::Any? = nil,
        @locations : Array(ToolCallLocation)? = nil,
        @entries : Array(PlanEntry)? = nil,
        @available_commands : Array(AvailableCommand)? = nil,
        @current_mode_id : String? = nil,
        @config_options : Array(SessionConfigOption)? = nil,
        @name : String? = nil,
      )
        @payload = content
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
    SESSION_LOAD      = JSON::RPC::Method(SessionLoadParams, SessionLoadResult).new("session/load")
    SESSION_PROMPT    = JSON::RPC::Method(SessionPromptParams, SessionPromptResult).new("session/prompt")
    SESSION_SET_MODE  = JSON::RPC::Method(SessionSetModeParams, SessionSetModeResult).new("session/set_mode")
    SET_CONFIG_OPTION = JSON::RPC::Method(SetConfigOptionParams, SetConfigOptionResult).new("session/set_config_option")
    SESSION_LIST      = JSON::RPC::Method(SessionListParams, SessionListResult).new("session/list")
    SESSION_RESUME    = JSON::RPC::Method(SessionResumeParams, SessionResumeResult).new("session/resume")
    SESSION_FORK      = JSON::RPC::Method(SessionForkParams, SessionForkResult).new("session/fork")
    SESSION_CLOSE     = JSON::RPC::Method(SessionCloseParams, SessionCloseResult).new("session/close")
    SESSION_CANCEL    = JSON::RPC::NotificationSpec(SessionCancelParams).new("session/cancel")

    # Agent -> Client reverse requests & streaming notifications
    REQUEST_PERMISSION = JSON::RPC::Method(PermissionRequestParams, PermissionResponseResult).new("session/request_permission")
    SESSION_UPDATE     = JSON::RPC::NotificationSpec(SessionUpdateParams).new("session/update")
  end
end
