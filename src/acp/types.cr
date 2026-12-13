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

  # Configuration describing an MCP server (stdio, HTTP, or SSE) that the ACP agent
  # should attach to its session.
  struct MCPServerConfig
    getter name : String
    getter type : String?
    getter command : String?
    getter args : Array(String)
    getter env : Hash(String, String)
    getter url : String?
    getter headers : Hash(String, String)

    def initialize(
      @name : String,
      @command : String,
      @args : Array(String) = [] of String,
      @env : Hash(String, String) = {} of String => String,
    )
      @type = nil
      @url = nil
      @headers = {} of String => String
    end

    def initialize(
      *,
      @name : String,
      @type : String,
      @url : String,
      @headers : Hash(String, String) = {} of String => String,
    )
      @command = nil
      @args = [] of String
      @env = {} of String => String
    end

    def self.stdio(
      name : String,
      command : String,
      args : Array(String) = [] of String,
      env : Hash(String, String) = {} of String => String,
    ) : self
      new(name: name, command: command, args: args, env: env)
    end

    def self.http(
      name : String,
      url : String,
      headers : Hash(String, String) = {} of String => String,
    ) : self
      new(name: name, type: "http", url: url, headers: headers)
    end

    def self.sse(
      name : String,
      url : String,
      headers : Hash(String, String) = {} of String => String,
    ) : self
      new(name: name, type: "sse", url: url, headers: headers)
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

  # Session mode metadata discovered from an ACP agent during `session/new` / `session/load`.
  struct ModeInfo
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

  # Combined model, mode, and reasoning-level options discovered from an ACP agent in one handshake.
  struct SessionOptions
    getter models : Array(ModelInfo)
    getter thought_levels : Array(ConfigChoice)
    getter modes : Array(ModeInfo)

    def initialize(
      @models : Array(ModelInfo),
      @thought_levels : Array(ConfigChoice),
      @modes : Array(ModeInfo) = [] of ModeInfo,
    )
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
