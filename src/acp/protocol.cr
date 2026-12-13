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

    struct InitializeResult
      include JSON::Serializable

      @[JSON::Field(key: "protocolVersion")]
      getter protocol_version : Int32?

      @[JSON::Field(key: "agentInfo")]
      getter agent_info : AgentInfo?

      def initialize(@protocol_version : Int32? = nil, @agent_info : AgentInfo? = nil)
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

    struct SessionNewResult
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      def initialize(@session_id : String)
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

    # Client -> Agent methods & notifications
    INITIALIZE     = JSON::RPC::Method(InitializeParams, InitializeResult).new("initialize")
    SESSION_NEW    = JSON::RPC::Method(SessionNewParams, SessionNewResult).new("session/new")
    SESSION_PROMPT = JSON::RPC::Method(SessionPromptParams, SessionPromptResult).new("session/prompt")
    SESSION_CANCEL = JSON::RPC::NotificationSpec(SessionCancelParams).new("session/cancel")

    # Agent -> Client reverse request & streaming notification
    REQUEST_PERMISSION = JSON::RPC::Method(PermissionRequestParams, PermissionResponseResult).new("session/request_permission")
    SESSION_UPDATE     = JSON::RPC::NotificationSpec(SessionUpdateParams).new("session/update")
  end
end
