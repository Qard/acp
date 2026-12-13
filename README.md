# acp

General-purpose Agent Client Protocol (ACP) JSON-RPC 2.0 client, server, and local agent registry for Crystal, built on [json-rpc](https://github.com/Qard/json-rpc).

Supports `@agentclientprotocol/codex-acp`, `@agentclientprotocol/claude-agent-acp`, `agy acp --stdio`, custom ACP adapters, and building your own Crystal-native ACP agents.

## Client Usage

```crystal
require "acp"

profile = ACP::Registry.profile("codex")
client = ACP::Client.for_profile(profile, client_info: ACP::ClientInfo.new("my-app", "0.1.0"))

result = client.run(
  system_prompt: "You are a helpful code reviewer.",
  user_prompt: "Summarize the project layout.",
  work_dir: Dir.current
)
puts result.text

# Discover models and reasoning levels advertised by the ACP adapter
opts = client.list_session_options
opts.models.each { |m| puts "#{m.id}#{m.current? ? " (current)" : ""}" }
opts.thought_levels.each { |lvl| puts "#{lvl.value}#{lvl.current? ? " (current)" : ""}" }

# Or open a persistent multi-turn session with a trusted adapter
session = client.connect(
  work_dir: Dir.current,
  fs_handler: ACP::LocalFSHandler.new
)
session.on_update { |u| print u.update.content.try(&.text) if u.update.session_update == "agent_message_chunk" }
sess = session.new_session(cwd: Dir.current)
session.prompt(sess.session_id, "Summarize the README.")
session.close
```

### Permissions and editor integration

Both clients reject permission requests by default. They choose `reject_once` or
return `cancelled` if there is no unambiguous one-time rejection. The built-in
Antigravity profile leaves adapter permission checks enabled. To grant access,
pass a `permission_handler` to `run` or `connect`. Inspect `request.tool_call`
and correlate partial details with previous updates by session ID and tool call ID.
Return the selected option ID from `request.options`, or a cancelled outcome when
the turn is cancelled. Older adapters may omit the call entirely.

`update.content` exposes a message block. `update.tool_content` exposes the array
of wrapped content blocks, diffs and terminal references on tool events. A diff
describes a tool call and does not itself authorize an edit.

Filesystem and terminal requests are independent of permission requests.
`LocalFSHandler.new` allows local reads. To allow direct disk writes use
`LocalFSHandler.new(writable: true)`. To run local programs pass
`terminal_manager: ACP::LocalTerminalManager.new`. These helpers have host
access. For editor buffers implement `ACP::FSHandler`, override `fs_capabilities`
to expose only supported methods, and enforce your project and approval policy
inside each handler. An adapter's own tools run with its process permissions.

## Server (Agent) Usage

```crystal
require "acp"

class MyAgent
  include ACP::Agent

  agent_info name: "my-agent", version: "0.1.0"

  def prompt(session : ACP::Session, prompt : Array(ACP::Protocol::PromptContent)) : ACP::StopReason
    session.tool_call("search-1", title: "Search codebase") do
      perm = session.request_permission([
        ACP::Protocol::PermissionOption.new("allow", kind: "allow_once"),
        ACP::Protocol::PermissionOption.new("deny", kind: "reject_once"),
      ], tool_call: ACP::Protocol::ToolCallUpdate.new("search-1", kind: "search", title: "Search codebase"))
      return ACP::StopReason::Refusal unless perm.selected?("allow")
    end

    session.send_text("Received: #{prompt_text(prompt)}")
    ACP::StopReason::EndTurn
  end
end

ACP::Server.new(MyAgent.new).run_stdio
```

`ACP::Session#invoke_tool` also integrates directly with [llm-tool](https://github.com/Qard/llm-tool) (`LLM::Tool` and `LLM::ToolRegistry`), automatically emitting `tool_call` (`running`) and `tool_call_update` (`completed` / `failed`) notifications around tool execution.
