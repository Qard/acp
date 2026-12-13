require "json-rpc"
require "llm-tool"
require "./protocol"

module ACP
  # Represents an active ACP session on the server (agent) side.
  #
  # Provides typed helpers for streaming `session/update` notifications,
  # requesting reverse `session/request_permission` approvals from the client,
  # and checking cooperative cancellation triggered by `session/cancel`.
  class Session
    getter id : String
    getter cwd : String
    getter mcp_servers : Array(Protocol::MCPServerEntry)
    getter model : String?
    property reasoning_level : String?
    getter connection : JSON::RPC::Connection

    @cancelled = Atomic(Bool).new(false)
    @next_tool_call_id = Atomic(Int64).new(0_i64)

    def initialize(
      @id : String,
      @cwd : String,
      @connection : JSON::RPC::Connection,
      @mcp_servers : Array(Protocol::MCPServerEntry) = [] of Protocol::MCPServerEntry,
      @model : String? = nil,
      @reasoning_level : String? = nil,
    )
    end

    # Returns `true` if the client sent `session/cancel` for this session's current turn.
    def cancelled? : Bool
      @cancelled.get
    end

    # Marks this session as cancelled (called automatically on `session/cancel`).
    def cancel : Nil
      @cancelled.set(true)
    end

    # Clears the cancellation flag at the start of a new `session/prompt` turn.
    def reset_cancellation : Nil
      @cancelled.set(false)
    end

    # Sends an arbitrary `session/update` notification to the client.
    def send_update(update : Protocol::SessionUpdateData) : Nil
      @connection.notify(
        Protocol::SESSION_UPDATE,
        Protocol::SessionUpdateParams.new(update: update, session_id: @id)
      )
    end

    # Streams an `agent_message_chunk` text fragment to the client.
    def send_text(text : String) : Nil
      send_update(
        Protocol::SessionUpdateData.new(
          session_update: "agent_message_chunk",
          content: Protocol::SessionUpdateContent.new(type: "text", text: text)
        )
      )
    end

    # Streams an `agent_thought_chunk` reasoning fragment to the client.
    def send_thought(text : String) : Nil
      send_update(
        Protocol::SessionUpdateData.new(
          session_update: "agent_thought_chunk",
          content: Protocol::SessionUpdateContent.new(type: "text", text: text)
        )
      )
    end

    # Emits a `tool_call` notification to the client.
    def tool_call(tool_call_id : String, *, title : String? = nil, status : String = "running") : Nil
      send_update(
        Protocol::SessionUpdateData.new(
          session_update: "tool_call",
          tool_call_id: tool_call_id,
          title: title || tool_call_id,
          status: status
        )
      )
    end

    # Emits a `tool_call_update` notification to the client.
    def tool_call_update(tool_call_id : String, *, title : String? = nil, status : String = "completed") : Nil
      send_update(
        Protocol::SessionUpdateData.new(
          session_update: "tool_call_update",
          tool_call_id: tool_call_id,
          title: title || tool_call_id,
          status: status
        )
      )
    end

    # Emits `tool_call` ("running"), yields to the block, and emits `tool_call_update`
    # ("completed" on success, or "failed" if an exception is raised).
    def tool_call(tool_call_id : String, *, title : String? = nil, &)
      tool_call(tool_call_id, title: title, status: "running")
      begin
        result = yield
        tool_call_update(tool_call_id, title: title, status: "completed")
        result
      rescue ex
        tool_call_update(tool_call_id, title: title, status: "failed")
        raise ex
      end
    end

    # Invokes an `LLM::Tool` while automatically streaming `tool_call` ("running")
    # and `tool_call_update` ("completed" or "failed") notifications to the client.
    def invoke_tool(
      tool : LLM::Tool,
      arguments : Hash(String, JSON::Any) | String = {} of String => JSON::Any,
      *,
      tool_call_id : String? = nil,
      title : String? = nil,
    ) : LLM::ToolResult
      call_id = tool_call_id || next_tool_call_id
      label = title || tool.name
      tool_call(call_id, title: label, status: "running")

      result = begin
        tool.invoke(arguments)
      rescue ex
        LLM::ToolResult.error("Tool '#{tool.name}' error: #{ex.message}")
      end

      status = result.is_error? ? "failed" : "completed"
      tool_call_update(call_id, title: label, status: status)
      result
    end

    # Looks up and invokes a tool by name from an `LLM::ToolRegistry` while automatically
    # streaming `tool_call` ("running") and `tool_call_update` ("completed" or "failed").
    def invoke_tool(
      registry : LLM::ToolRegistry,
      name : String,
      arguments : Hash(String, JSON::Any) | String = {} of String => JSON::Any,
      *,
      tool_call_id : String? = nil,
      title : String? = nil,
    ) : LLM::ToolResult
      call_id = tool_call_id || next_tool_call_id
      label = title || name
      tool_call(call_id, title: label, status: "running")

      result = registry.invoke(name, arguments)
      status = result.is_error? ? "failed" : "completed"
      tool_call_update(call_id, title: label, status: status)
      result
    end

    # Sends a reverse `session/request_permission` JSON-RPC request to the client
    # and awaits the client's typed decision.
    def request_permission(
      options : Array(Protocol::PermissionOption),
      *,
      timeout : Time::Span? = nil,
    ) : Protocol::PermissionResponseResult
      params = Protocol::PermissionRequestParams.new(options: options, session_id: @id)
      @connection.call(Protocol::REQUEST_PERMISSION, params, timeout: timeout)
    end

    private def next_tool_call_id : String
      "#{@id}-tool-#{@next_tool_call_id.add(1_i64) + 1_i64}"
    end
  end
end
