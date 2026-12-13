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

# Or open a persistent multi-turn ClientSession with fs/* and terminal/* capabilities
session = client.connect(
  work_dir: Dir.current,
  fs_handler: ACP::LocalFSHandler.new,
  terminal_manager: ACP::LocalTerminalManager.new
)
session.on_update { |u| print u.update.content.try(&.text) if u.update.session_update == "agent_message_chunk" }
sess = session.new_session(cwd: Dir.current)
session.prompt(sess.session_id, "Run the tests and report any failures.")
session.close
```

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
      ])
      return ACP::StopReason::Refusal unless perm.selected?("allow")
    end

    session.send_text("Received: #{prompt_text(prompt)}")
    ACP::StopReason::EndTurn
  end
end

ACP::Server.new(MyAgent.new).run_stdio
```

`ACP::Session#invoke_tool` also integrates directly with [llm-tool](https://github.com/Qard/llm-tool) (`LLM::Tool` and `LLM::ToolRegistry`), automatically emitting `tool_call` (`running`) and `tool_call_update` (`completed` / `failed`) notifications around tool execution.
