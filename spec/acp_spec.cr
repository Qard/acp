require "./spec_helper"

describe ACP do
  it "discovers local ACP profiles including codex, claude, agy, and custom" do
    profs = ACP::Registry.profiles
    profs.has_key?("codex").should be_true
    profs.has_key?("claude").should be_true
    profs.has_key?("agy").should be_true
    profs.has_key?("custom").should be_true
    profs["codex"].label.should eq("Codex")
    ACP::Registry.profile("openai").id.should eq("codex")
    ACP::Registry.profile("anthropic").id.should eq("claude")
    ACP::Registry.profile("gemini").id.should eq("agy")
  end

  it "completes a full ACP JSON-RPC 2.0 handshake, permission grant, tool streaming, and message aggregation" do
    client = ACP::Client.new("codex", "codex-acp", client_info: ACP::ClientInfo.new("test-client", "0.2.0"))
    to_agent_r, to_agent_w = IO.pipe
    from_agent_r, from_agent_w = IO.pipe

    mcp_cfg = ACP::MCPServerConfig.new(
      name: "demo-mcp",
      command: "/usr/local/bin/demo",
      args: ["--mcp-server"],
      env: {"MODE" => "readonly"}
    )

    received_client = ""
    received_mcp_name = ""
    granted_option = ""

    agent_conn = JSON::RPC::Connection.new(JSON::RPC::Transports::Line.new(to_agent_r, from_agent_w))
    agent_conn.handle(ACP::Protocol::INITIALIZE) do |params|
      received_client = params.client_info.name
      ACP::Protocol::InitializeResult.new(
        protocol_version: 1,
        agent_info: ACP::Protocol::AgentInfo.new(name: "codex-acp", version: "0.1")
      )
    end
    agent_conn.handle(ACP::Protocol::SESSION_NEW) do |params|
      received_mcp_name = params.mcp_servers.first.name
      ACP::Protocol::SessionNewResult.new(session_id: "sess-1")
    end
    agent_conn.handle(ACP::Protocol::SESSION_PROMPT) do |params|
      perm = agent_conn.call(
        ACP::Protocol::REQUEST_PERMISSION,
        ACP::Protocol::PermissionRequestParams.new(
          session_id: params.session_id,
          options: [
            ACP::Protocol::PermissionOption.new(option_id: "deny", kind: "reject_once"),
            ACP::Protocol::PermissionOption.new(option_id: "allow_all", kind: "allow_always"),
          ]
        )
      )
      granted_option = perm.outcome.option_id || ""

      agent_conn.notify(
        ACP::Protocol::SESSION_UPDATE,
        ACP::Protocol::SessionUpdateParams.new(
          session_id: params.session_id,
          update: ACP::Protocol::SessionUpdateData.new(
            session_update: "tool_call",
            title: "demo-mcp/inspect",
            status: "running"
          )
        )
      )
      agent_conn.notify(
        ACP::Protocol::SESSION_UPDATE,
        ACP::Protocol::SessionUpdateParams.new(
          session_id: params.session_id,
          update: ACP::Protocol::SessionUpdateData.new(
            session_update: "agent_message_chunk",
            content: ACP::Protocol::SessionUpdateContent.new(type: "text", text: "Hello ")
          )
        )
      )
      agent_conn.notify(
        ACP::Protocol::SESSION_UPDATE,
        ACP::Protocol::SessionUpdateParams.new(
          session_id: params.session_id,
          update: ACP::Protocol::SessionUpdateData.new(
            session_update: "agent_message_chunk",
            content: ACP::Protocol::SessionUpdateContent.new(type: "text", text: "world!")
          )
        )
      )
      ACP::Protocol::SessionPromptResult.new(stop_reason: "end_turn")
    end
    agent_conn.start

    seen_tools = [] of String
    res = client.run_on_streams(
      to_agent_w,
      from_agent_r,
      system_prompt: "System prompt.",
      user_prompt: "User prompt.",
      work_dir: Dir.current,
      mcp_servers: [mcp_cfg],
      model: "gpt-5-codex",
      progress: ->(_note : String, tool_title : String?) { seen_tools << tool_title if tool_title; nil }
    )

    agent_conn.close
    to_agent_w.close
    from_agent_r.close
    to_agent_r.close
    from_agent_w.close

    received_client.should eq("test-client")
    received_mcp_name.should eq("demo-mcp")
    granted_option.should eq("allow_all")
    seen_tools.should eq(["demo-mcp/inspect"])
    res.text.should eq("Hello world!")
    res.tool_events.should eq([{"demo-mcp/inspect", "running"}])
  end

  it "runs over any JSON::RPC::Transport such as Transports::Memory" do
    client_t, agent_t = JSON::RPC::Transports::Memory.pair
    agent_conn = JSON::RPC::Connection.new(agent_t)

    agent_conn.handle(ACP::Protocol::INITIALIZE) { |_params| ACP::Protocol::InitializeResult.new(protocol_version: 1) }
    agent_conn.handle(ACP::Protocol::SESSION_NEW) { |_params| ACP::Protocol::SessionNewResult.new("mem-sess") }
    agent_conn.handle(ACP::Protocol::SESSION_PROMPT) do |params|
      agent_conn.notify(
        ACP::Protocol::SESSION_UPDATE,
        ACP::Protocol::SessionUpdateParams.new(
          session_id: params.session_id,
          update: ACP::Protocol::SessionUpdateData.new(
            session_update: "agent_message_chunk",
            content: ACP::Protocol::SessionUpdateContent.new(type: "text", text: "in-memory ok")
          )
        )
      )
      ACP::Protocol::SessionPromptResult.new("end_turn")
    end
    agent_conn.start

    client = ACP::Client.new("mem", "mem-acp")
    res = client.run_on_transport(
      client_t,
      system_prompt: "",
      user_prompt: "ping",
      work_dir: Dir.current
    )
    agent_conn.close

    res.text.should eq("in-memory ok")
  end
end
