require "json"
require "./version"

module ACP
  class Error < Exception
  end

  struct ClientInfo
    include JSON::Serializable

    getter name : String
    getter version : String

    def initialize(@name : String = "acp-crystal", @version : String = ACP::VERSION)
    end
  end

  # Configuration describing an MCP server that the ACP agent should spawn and
  # attach to its session.
  struct MCPServerConfig
    getter name : String
    getter command : String
    getter args : Array(String)
    getter env : Hash(String, String)

    def initialize(
      @name : String,
      @command : String,
      @args : Array(String) = [] of String,
      @env : Hash(String, String) = {} of String => String,
    )
    end
  end

  struct AgentProfile
    getter id : String
    getter label : String
    getter command : String?
    getter args : Array(String)
    getter? ready : Bool
    getter note : String

    def initialize(@id, @label, @command, @args, @ready, @note)
    end
  end

  struct RunResult
    getter agent : String
    getter model : String?
    getter text : String
    getter tool_events : Array(Tuple(String, String))

    def initialize(@agent, @text, @model = nil, @tool_events = [] of Tuple(String, String))
    end
  end

  # Model metadata discovered from an ACP agent during `session/new`.
  struct ModelInfo
    getter id : String
    getter name : String
    getter description : String?
    getter? current : Bool

    def initialize(
      @id : String,
      name : String? = nil,
      @description : String? = nil,
      @current : Bool = false,
    )
      @name = name || @id
    end
  end

  # A selectable option (e.g. a reasoning / `thought_level` choice) from ACP `configOptions`.
  struct ConfigChoice
    getter value : String
    getter name : String
    getter description : String?
    getter? current : Bool

    def initialize(
      @value : String,
      name : String? = nil,
      @description : String? = nil,
      @current : Bool = false,
    )
      @name = name || @value
    end
  end

  # Combined model and reasoning-level options discovered from an ACP agent in one handshake.
  struct SessionOptions
    getter models : Array(ModelInfo)
    getter thought_levels : Array(ConfigChoice)

    def initialize(@models : Array(ModelInfo), @thought_levels : Array(ConfigChoice))
    end
  end

  # Standard ACP stop reasons returned at the end of a `session/prompt` turn.
  enum StopReason
    EndTurn
    MaxTokens
    MaxTurnRequests
    Refusal
    Cancelled

    def to_wire : String
      to_s.underscore
    end
  end
end
