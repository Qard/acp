require "./spec_helper"

class DemoAgent
  include ACP::Agent

  agent_info name: "demo-agent", version: "0.3.0"

  getter seen_cwds = [] of String
  getter seen_mcp_names = [] of String
  getter last_permission : String? = nil

  def on_session_new(session : ACP::Session) : Nil
    @seen_cwds << session.cwd
    session.mcp_servers.each { |srv| @seen_mcp_names << srv.name }
  end

  def prompt(session : ACP::Session, prompt : Array(ACP::Protocol::PromptContent)) : ACP::StopReason
    text = prompt_text(prompt)

    session.tool_call("tool-1", title: "demo/search") do
      perm = session.request_permission([
        ACP::Protocol::PermissionOption.new("deny", kind: "reject_once"),
        ACP::Protocol::PermissionOption.new("allow", kind: "allow_once"),
      ], tool_call: ACP::Protocol::ToolCallUpdate.new("tool-1", title: "demo/search", kind: "search"))
      @last_permission = perm.option_id
      unless perm.selected?("allow")
        session.send_text("permission denied")
        return ACP::StopReason::Refusal
      end
    end

    session.send_text("Echo: ")
    session.send_text(text)
    ACP::StopReason::EndTurn
  end
end

class CancellableAgent
  include ACP::Agent

  agent_info name: "cancellable-agent"

  getter started = Channel(String).new(1)
  getter? cancel_hook_called = false

  def on_cancel(session : ACP::Session) : Nil
    @cancel_hook_called = true
  end

  def prompt(session : ACP::Session, prompt : Array(ACP::Protocol::PromptContent)) : ACP::StopReason
    @started.send(session.id)
    50.times do
      if session.cancelled?
        session.send_text("cancelled")
        return ACP::StopReason::Cancelled
      end
      sleep 10.milliseconds
    end
    session.send_text("completed")
    ACP::StopReason::EndTurn
  end
end

describe ACP::Server do
  it "serves an ACP::Agent end-to-end against ACP::Client over Memory transport" do
    client_t, server_t = JSON::RPC::Transports::Memory.pair
    agent = DemoAgent.new
    server = ACP::Server.new(agent)
    spawn { server.serve(server_t) }

    progress_notes = [] of String
    client = ACP::Client.new("demo", "demo-agent")
    mcp_cfg = ACP::MCPServerConfig.new(name: "docs-mcp", command: "/bin/docs-mcp")

    res = client.run_on_transport(
      client_t,
      system_prompt: "",
      user_prompt: "hello acp",
      work_dir: "/tmp/work",
      mcp_servers: [mcp_cfg],
      permission_handler: ->(request : ACP::Protocol::PermissionRequestParams) do
        request.tool_call.try(&.tool_call_id).should eq("tool-1")
        ACP::Protocol::PermissionResponseResult.new(ACP::Protocol::PermissionOutcome.selected("allow"))
      end,
      progress: ->(note : String, _tool : String?) { progress_notes << note; nil }
    )

    agent.seen_cwds.should eq(["/tmp/work"])
    agent.seen_mcp_names.should eq(["docs-mcp"])
    agent.last_permission.should eq("allow")
    res.text.should eq("Echo: hello acp")
    res.tool_events.should eq([{"demo/search", "running"}])
    progress_notes.any?(&.includes?("demo/search (completed)")).should be_true
  end

  it "respects custom client permission_handler rejections" do
    client_t, server_t = JSON::RPC::Transports::Memory.pair
    agent = DemoAgent.new
    server = ACP::Server.new(agent)
    spawn { server.serve(server_t) }

    client = ACP::Client.new("demo", "demo-agent")
    deny_all = ->(_params : ACP::Protocol::PermissionRequestParams) do
      ACP::Protocol::PermissionResponseResult.new(ACP::Protocol::PermissionOutcome.selected("deny"))
    end

    res = client.run_on_transport(
      client_t,
      system_prompt: "",
      user_prompt: "restricted",
      work_dir: Dir.current,
      permission_handler: deny_all
    )

    agent.last_permission.should eq("deny")
    res.text.should eq("permission denied")
  end

  it "serves over IO pipes via run_stdio" do
    c2s_r, c2s_w = IO.pipe
    s2c_r, s2c_w = IO.pipe

    agent = DemoAgent.new
    server = ACP::Server.new(agent)
    spawn { server.run_stdio(c2s_r, s2c_w) }

    client = ACP::Client.new("demo", "demo-agent")
    res = client.run_on_streams(
      c2s_w,
      s2c_r,
      system_prompt: "",
      user_prompt: "via pipes",
      work_dir: Dir.current
    )

    c2s_w.close
    s2c_r.close
    c2s_r.close
    s2c_w.close

    res.text.should eq("permission denied")
  end

  it "supports cooperative cancellation via session/cancel and rejects unknown sessions" do
    client_t, server_t = JSON::RPC::Transports::Memory.pair
    agent = CancellableAgent.new
    server = ACP::Server.new(agent)
    spawn { server.serve(server_t) }

    conn = JSON::RPC::Connection.new(client_t)
    conn.start

    begin
      init = conn.call(ACP::Protocol::INITIALIZE, ACP::Protocol::InitializeParams.new(ACP::ClientInfo.new))
      init.agent_info.try(&.name).should eq("cancellable-agent")

      sess = conn.call(ACP::Protocol::SESSION_NEW, ACP::Protocol::SessionNewParams.new(cwd: Dir.current))

      # Unknown session returns -32602 Invalid params
      err = expect_raises(JSON::RPC::RemoteError) do
        conn.call(
          ACP::Protocol::SESSION_PROMPT,
          ACP::Protocol::SessionPromptParams.new("sess-unknown", [ACP::Protocol::PromptContent.text("hi")])
        )
      end
      err.code.should eq(JSON::RPC::ErrorCode::INVALID_PARAMS)

      # Start a prompt and cancel it mid-flight
      prompt_result_ch = Channel(ACP::Protocol::SessionPromptResult).new(1)
      spawn do
        prompt_result_ch.send(
          conn.call(
            ACP::Protocol::SESSION_PROMPT,
            ACP::Protocol::SessionPromptParams.new(sess.session_id, [ACP::Protocol::PromptContent.text("long task")])
          )
        )
      end

      active_session_id = agent.started.receive
      conn.notify(ACP::Protocol::SESSION_CANCEL, ACP::Protocol::SessionCancelParams.new(active_session_id))

      prompt_res = prompt_result_ch.receive
      prompt_res.stop_reason.should eq("cancelled")
      agent.cancel_hook_called?.should be_true
    ensure
      conn.close
    end
  end

  it "executes typed LLM::Tool instances via session.invoke_tool with status streaming" do
    client_t, server_t = JSON::RPC::Transports::Memory.pair
    server = ACP::Server.new(ToolRunnerAgent.new)
    spawn { server.serve(server_t) }

    progress_notes = [] of String
    client = ACP::Client.new("tool-runner", "tool-runner")
    res = client.run_on_transport(
      client_t,
      system_prompt: "",
      user_prompt: "run",
      work_dir: Dir.current,
      progress: ->(note : String, _tool : String?) { progress_notes << note; nil }
    )

    res.text.should eq("sum=42|err=true")
    res.tool_events.should eq([{"sum_tool", "running"}, {"missing_tool", "running"}])
    progress_notes.any?(&.includes?("sum_tool (completed)")).should be_true
    progress_notes.any?(&.includes?("missing_tool (failed)")).should be_true
  end

  it "lists models and thought_levels and applies reasoning_level via session/set_config_option" do
    client_t, server_t = JSON::RPC::Transports::Memory.pair
    server = ACP::Server.new(MultiModelAgent.new)
    spawn { server.serve(server_t) }

    client = ACP::Client.new("multi-model", "multi-model")
    opts = client.list_session_options_on_transport(client_t)

    opts.models.size.should eq(2)
    opts.models[0].id.should eq("fast-1")
    opts.models[0].name.should eq("Fast 1")
    opts.models[0].description.should eq("Low latency")
    opts.models[0].current?.should be_false

    opts.models[1].id.should eq("pro-2")
    opts.models[1].name.should eq("Pro 2")
    opts.models[1].current?.should be_true

    opts.thought_levels.map(&.value).should eq(["low", "medium", "high"])
    opts.thought_levels[1].current?.should be_true

    # Pass reasoning_level through run_on_transport
    client_t2, server_t2 = JSON::RPC::Transports::Memory.pair
    agent2 = MultiModelAgent.new
    spawn { ACP::Server.new(agent2).serve(server_t2) }

    res = client.run_on_transport(
      client_t2,
      system_prompt: "",
      user_prompt: "think hard",
      work_dir: Dir.current,
      reasoning_level: "high"
    )
    res.text.should eq("reasoning=high")
  end

  it "extracts models from grouped configOptions and legacy models.availableModels" do
    grouped_json = <<-JSON
      {
        "sessionId": "s1",
        "configOptions": [
          {
            "id": "models",
            "name": "Model",
            "category": "model",
            "type": "select",
            "currentValue": "claude-sonnet-4-5",
            "options": [
              {
                "group": "anthropic",
                "name": "Anthropic",
                "options": [
                  {"value": "claude-sonnet-4-5", "name": "Claude Sonnet 4.5", "description": "Balanced"}
                ]
              }
            ]
          }
        ]
      }
      JSON
    grouped = ACP::Protocol::SessionNewResult.from_json(grouped_json).extract_models
    grouped.size.should eq(1)
    grouped.first.id.should eq("claude-sonnet-4-5")
    grouped.first.name.should eq("Claude Sonnet 4.5")
    grouped.first.current?.should be_true

    legacy_json = <<-JSON
      {
        "sessionId": "s2",
        "models": {
          "currentModelId": "gpt-5-codex",
          "availableModels": [
            {"modelId": "gpt-5-codex", "name": "GPT-5 Codex", "description": "Coding model"},
            {"modelId": "gpt-5-mini", "name": "GPT-5 Mini"}
          ]
        }
      }
      JSON
    legacy = ACP::Protocol::SessionNewResult.from_json(legacy_json).extract_models
    legacy.map(&.id).should eq(["gpt-5-codex", "gpt-5-mini"])
    legacy[0].current?.should be_true
    legacy[1].current?.should be_false
  end

  it "authenticates via Protocol::AUTHENTICATE when auth_method is set and surfaces available authMethods on -32000" do
    # 1. Without auth_method -> surfaces available authMethods in error
    client_t1, server_t1 = JSON::RPC::Transports::Memory.pair
    spawn { ACP::Server.new(AuthRequiredAgent.new).serve(server_t1) }

    unauth_client = ACP::Client.new("gated", "gated")
    err = expect_raises(ACP::Error, /available authMethods: api-key, oauth/) do
      unauth_client.run_on_transport(client_t1, system_prompt: "", user_prompt: "hi", work_dir: Dir.current)
    end
    err.message.to_s.should contain("Authentication required")

    # 2. With auth_method -> calls authenticate before session/new and succeeds
    client_t2, server_t2 = JSON::RPC::Transports::Memory.pair
    agent2 = AuthRequiredAgent.new
    spawn { ACP::Server.new(agent2).serve(server_t2) }

    auth_client = ACP::Client.new("gated", "gated", auth_method: "api-key")
    res = auth_client.run_on_transport(client_t2, system_prompt: "", user_prompt: "hi", work_dir: Dir.current)
    agent2.authenticated_method.should eq("api-key")
    res.text.should eq("authed via api-key")
  end
end

class AuthRequiredAgent
  include ACP::Agent

  agent_info name: "auth-agent", version: "0.1.0"

  getter authenticated_method : String? = nil

  def auth_methods : Array(ACP::Protocol::AuthMethod)
    [
      ACP::Protocol::AuthMethod.new("api-key", name: "API Key"),
      ACP::Protocol::AuthMethod.new("oauth", name: "OAuth"),
    ]
  end

  def on_authenticate(method_id : String) : Nil
    @authenticated_method = method_id
  end

  def on_session_new(session : ACP::Session) : Nil
    unless @authenticated_method
      raise JSON::RPC::Error.new(-32000, "Authentication required")
    end
  end

  def prompt(session : ACP::Session, prompt : Array(ACP::Protocol::PromptContent)) : ACP::StopReason
    session.send_text("authed via #{@authenticated_method}")
    ACP::StopReason::EndTurn
  end
end

class MultiModelAgent
  include ACP::Agent

  agent_info name: "multi-model", version: "0.1.0"

  def available_models : Array(ACP::ModelInfo)
    [
      ACP::ModelInfo.new("fast-1", name: "Fast 1", description: "Low latency"),
      ACP::ModelInfo.new("pro-2", name: "Pro 2", description: "Deep reasoning", current: true),
    ]
  end

  def available_thought_levels : Array(ACP::ConfigChoice)
    [
      ACP::ConfigChoice.new("low", name: "Low"),
      ACP::ConfigChoice.new("medium", name: "Medium", current: true),
      ACP::ConfigChoice.new("high", name: "High"),
    ]
  end

  def prompt(session : ACP::Session, prompt : Array(ACP::Protocol::PromptContent)) : ACP::StopReason
    session.send_text("reasoning=#{session.reasoning_level}")
    ACP::StopReason::EndTurn
  end
end

class SumAcpTool
  include LLM::Tool

  tool_name "sum_tool"
  auto_register false
  description "Add two integers"

  def call(a : Int64, b : Int64) : Int64
    a + b
  end
end

class ToolRunnerAgent
  include ACP::Agent

  agent_info name: "tool-runner", version: "0.1.0"

  def prompt(session : ACP::Session, prompt : Array(ACP::Protocol::PromptContent)) : ACP::StopReason
    registry = LLM::ToolRegistry.new
    registry.register(SumAcpTool)

    ok_res = session.invoke_tool(registry, "sum_tool", %({"a":20,"b":22}))
    err_res = session.invoke_tool(registry, "missing_tool", "{}")

    session.send_text("sum=#{ok_res.content}|err=#{err_res.is_error?}")
    ACP::StopReason::EndTurn
  end
end
