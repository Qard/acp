# acp

General-purpose Agent Client Protocol (ACP) JSON-RPC 2.0 client and local agent registry for Crystal, built on [json-rpc](https://github.com/Qard/json-rpc).

Supports `@agentclientprotocol/codex-acp`, `@agentclientprotocol/claude-agent-acp`, `agy acp --stdio`, and custom ACP adapters, with MCP server attachment, streaming tool events, and reverse permission handling.

## Usage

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
```
