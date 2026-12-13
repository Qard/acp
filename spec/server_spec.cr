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
      ])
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

    res.text.should eq("Echo: via pipes")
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
