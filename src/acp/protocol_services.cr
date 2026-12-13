require "json-rpc"
require "./protocol"

module ACP
  module Protocol
    # --- Filesystem Reverse Capability (Agent -> Client) ---

    struct FSReadTextFileParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      getter path : String

      @[JSON::Field(emit_null: false)]
      getter line : Int32?

      @[JSON::Field(emit_null: false)]
      getter limit : Int32?

      def initialize(@session_id : String, @path : String, @line : Int32? = nil, @limit : Int32? = nil)
      end
    end

    struct FSReadTextFileResult
      include JSON::Serializable

      getter content : String

      def initialize(@content : String)
      end
    end

    struct FSWriteTextFileParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      getter path : String
      getter content : String

      def initialize(@session_id : String, @path : String, @content : String)
      end
    end

    struct FSWriteTextFileResult
      include JSON::Serializable

      def initialize
      end
    end

    # --- Terminal Reverse Capability (Agent -> Client) ---

    struct TerminalCreateParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      getter command : String

      @[JSON::Field(emit_null: false)]
      getter args : Array(String)?

      @[JSON::Field(emit_null: false)]
      getter env : Array(EnvVar)?

      @[JSON::Field(emit_null: false)]
      getter cwd : String?

      @[JSON::Field(key: "outputByteLimit", emit_null: false)]
      getter output_byte_limit : Int64?

      def initialize(
        @session_id : String,
        @command : String,
        @args : Array(String)? = nil,
        @env : Array(EnvVar)? = nil,
        @cwd : String? = nil,
        @output_byte_limit : Int64? = nil,
      )
      end
    end

    struct TerminalCreateResult
      include JSON::Serializable

      @[JSON::Field(key: "terminalId")]
      getter terminal_id : String

      def initialize(@terminal_id : String)
      end
    end

    struct TerminalExitStatus
      include JSON::Serializable

      @[JSON::Field(key: "exitCode", emit_null: false)]
      getter exit_code : Int32?

      @[JSON::Field(emit_null: false)]
      getter signal : String?

      def initialize(@exit_code : Int32? = nil, @signal : String? = nil)
      end
    end

    struct TerminalOutputParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      @[JSON::Field(key: "terminalId")]
      getter terminal_id : String

      def initialize(@session_id : String, @terminal_id : String)
      end
    end

    struct TerminalOutputResult
      include JSON::Serializable

      getter output : String
      getter? truncated : Bool

      @[JSON::Field(key: "exitStatus", emit_null: false)]
      getter exit_status : TerminalExitStatus?

      def initialize(
        @output : String,
        @truncated : Bool = false,
        @exit_status : TerminalExitStatus? = nil,
      )
      end
    end

    struct TerminalWaitForExitParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      @[JSON::Field(key: "terminalId")]
      getter terminal_id : String

      def initialize(@session_id : String, @terminal_id : String)
      end
    end

    struct TerminalWaitForExitResult
      include JSON::Serializable

      @[JSON::Field(key: "exitCode", emit_null: false)]
      getter exit_code : Int32?

      @[JSON::Field(emit_null: false)]
      getter signal : String?

      def initialize(@exit_code : Int32? = nil, @signal : String? = nil)
      end
    end

    struct TerminalKillParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      @[JSON::Field(key: "terminalId")]
      getter terminal_id : String

      def initialize(@session_id : String, @terminal_id : String)
      end
    end

    struct TerminalKillResult
      include JSON::Serializable

      def initialize
      end
    end

    struct TerminalReleaseParams
      include JSON::Serializable

      @[JSON::Field(key: "sessionId")]
      getter session_id : String

      @[JSON::Field(key: "terminalId")]
      getter terminal_id : String

      def initialize(@session_id : String, @terminal_id : String)
      end
    end

    struct TerminalReleaseResult
      include JSON::Serializable

      def initialize
      end
    end

    FS_READ_TEXT_FILE      = JSON::RPC::Method(FSReadTextFileParams, FSReadTextFileResult).new("fs/read_text_file")
    FS_WRITE_TEXT_FILE     = JSON::RPC::Method(FSWriteTextFileParams, FSWriteTextFileResult).new("fs/write_text_file")
    TERMINAL_CREATE        = JSON::RPC::Method(TerminalCreateParams, TerminalCreateResult).new("terminal/create")
    TERMINAL_OUTPUT        = JSON::RPC::Method(TerminalOutputParams, TerminalOutputResult).new("terminal/output")
    TERMINAL_WAIT_FOR_EXIT = JSON::RPC::Method(TerminalWaitForExitParams, TerminalWaitForExitResult).new("terminal/wait_for_exit")
    TERMINAL_KILL          = JSON::RPC::Method(TerminalKillParams, TerminalKillResult).new("terminal/kill")
    TERMINAL_RELEASE       = JSON::RPC::Method(TerminalReleaseParams, TerminalReleaseResult).new("terminal/release")
  end
end
