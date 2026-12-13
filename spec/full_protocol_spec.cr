require "./spec_helper"
require "file_utils"

class FullSpecAgent
  include ACP::Agent

  agent_info name: "full-spec-agent", version: "1.0.0"

  getter seen_client_caps : ACP::Protocol::ClientCapabilities? = nil
  getter seen_http_mcp_url : String? = nil
  getter loaded_sessions = [] of String
  getter resumed_sessions = [] of String
  getter forked_pairs = [] of Tuple(String, String)
  getter closed_sessions = [] of String
  getter history = Hash(String, Array(Tuple(String, String))).new

  def agent_capabilities : ACP::Protocol::AgentCapabilities?
    ACP::Protocol::AgentCapabilities.new(
      load_session: true,
      prompt_capabilities: ACP::Protocol::PromptCapabilities.new(image: true, audio: true, embedded_context: true),
      mcp_capabilities: ACP::Protocol::MCPCapabilities.new(http: true, sse: true),
      session_capabilities: ACP::Protocol::SessionCapabilities.new(
        list: JSON.parse("{}"),
        resume: JSON.parse("{}"),
        fork: JSON.parse("{}"),
        close: JSON.parse("{}")
      )
    )
  end

  def available_modes : Array(ACP::ModeInfo)
    [
      ACP::ModeInfo.new("code", name: "Code", current: true),
      ACP::ModeInfo.new("ask", name: "Ask"),
    ]
  end

  def on_initialize(params : ACP::Protocol::InitializeParams) : ACP::Protocol::InitializeResult
    @seen_client_caps = params.client_capabilities
    super
  end

  def on_session_new(session : ACP::Session) : Nil
    @history[session.id] = [] of Tuple(String, String)
    if http_srv = session.mcp_servers.find { |srv| srv.type == "http" }
      @seen_http_mcp_url = http_srv.url
    end
  end

  def on_session_load(session : ACP::Session) : Nil
    @loaded_sessions << session.id
    if turns = @history[session.id]?
      turns.each do |user_msg, agent_msg|
        session.send_user_text(user_msg)
        session.send_text(agent_msg)
      end
    end
  end

  def on_set_mode(session : ACP::Session, mode_id : String) : Nil
    session.send_mode_update(mode_id)
  end

  def on_session_resume(session : ACP::Session) : Nil
    @resumed_sessions << session.id
  end

  def on_session_fork(source : ACP::Session, forked : ACP::Session) : Nil
    @forked_pairs << {source.id, forked.id}
    @history[forked.id] = (@history[source.id]? || [] of Tuple(String, String)).dup
  end

  def on_session_close(session : ACP::Session) : Nil
    @closed_sessions << session.id
  end

  def prompt(session : ACP::Session, prompt : Array(ACP::Protocol::PromptContent)) : ACP::StopReason
    text = prompt_text(prompt)

    case text
    when "plan"
      session.send_thought("Thinking...")
      session.send_plan([ACP::Protocol::PlanEntry.new("Step 1", priority: "high", status: "in_progress")])
      session.send_available_commands([ACP::Protocol::AvailableCommand.new("reset", "Reset context")])
      reply = "mode=#{session.mode} blocks=#{prompt.size}"
      session.send_text(reply)
      @history[session.id] << {text, reply}
    when /^fs_test:(.+)$/
      path = $1
      session.write_text_file(path, "line1\nline2\nline3")
      sliced = session.read_text_file(path, line: 2, limit: 2)
      session.send_text(sliced)
    when "term_test"
      term_id = session.create_terminal("/bin/sh", ["-c", "echo hello-from-term"])
      exit_res = session.wait_for_terminal_exit(term_id)
      out_res = session.terminal_output(term_id)
      session.release_terminal(term_id)
      session.send_text("code=#{exit_res.exit_code} out=#{out_res.output.strip}")
    else
      session.send_text("echo:#{text}")
      @history[session.id] << {text, "echo:#{text}"}
    end

    ACP::StopReason::EndTurn
  end
end

describe "Full ACP v1 Protocol Coverage" do
  it "supports persistent ClientSession, modes, capabilities, rich updates, and session lifecycle" do
    client_t, server_t = JSON::RPC::Transports::Memory.pair
    agent = FullSpecAgent.new
    spawn { ACP::Server.new(agent).serve(server_t) }

    updates = [] of ACP::Protocol::SessionUpdateData
    client = ACP::Client.new("full", "full")
    session = client.connect_transport(
      client_t,
      fs_handler: ACP::LocalFSHandler.new,
      terminal_manager: ACP::LocalTerminalManager.new
    )
    session.on_update { |params| updates << params.update }

    begin
      init = session.init_result
      init.should_not be_nil
      if init
        init.agent_capabilities.try(&.load_session?).should be_true
        init.agent_capabilities.try(&.mcp_capabilities.try(&.http?)).should be_true
        init.agent_capabilities.try(&.session_capabilities.try(&.fork?)).should be_true
      end
      agent.seen_client_caps.try(&.fs.try(&.read_text_file?)).should be_true
      agent.seen_client_caps.try(&.terminal?).should be_true

      # Create session with HTTP MCP server
      http_mcp = ACP::MCPServerConfig.http("remote-mcp", "https://mcp.example.com/rpc", {"Authorization" => "Bearer tok"})
      new_res = session.new_session(cwd: "/tmp/proj", mcp_servers: [http_mcp])
      agent.seen_http_mcp_url.should eq("https://mcp.example.com/rpc")
      new_res.extract_modes.map(&.id).should eq(["code", "ask"])
      new_res.extract_modes.first.current?.should be_true

      # Switch mode
      session.set_mode(new_res.session_id, "ask")
      updates.any? { |upd| upd.session_update == "current_mode_update" && upd.current_mode_id == "ask" }.should be_true

      # Multi-block prompt + rich updates (thought, plan, available_commands)
      prompt_res = session.prompt(
        new_res.session_id,
        [
          ACP::Protocol::PromptContent.text("plan"),
          ACP::Protocol::PromptContent.resource_link("file:///a.cr", "a.cr", mime_type: "text/plain"),
        ]
      )
      prompt_res.stop_reason.should eq("end_turn")
      updates.any? { |upd| upd.session_update == "agent_thought_chunk" }.should be_true
      updates.any? { |upd| upd.session_update == "plan" && upd.entries.try(&.first.content) == "Step 1" }.should be_true
      updates.any? { |upd| upd.session_update == "available_commands_update" }.should be_true
      updates.any? { |upd| upd.session_update == "agent_message_chunk" && upd.content.try(&.text) == "mode=ask blocks=2" }.should be_true

      # session/list
      listed = session.list_sessions(cwd: "/tmp/proj")
      listed.sessions.map(&.session_id).should eq([new_res.session_id])

      # session/fork & session/resume
      forked = session.fork_session(new_res.session_id, cwd: "/tmp/proj")
      forked.session_id.should_not eq(new_res.session_id)
      agent.forked_pairs.should eq([{new_res.session_id, forked.session_id}])

      session.resume_session(forked.session_id, cwd: "/tmp/proj")
      agent.resumed_sessions.should eq([forked.session_id])

      # session/load replays history via user_message_chunk + agent_message_chunk
      updates.clear
      session.load_session(new_res.session_id, cwd: "/tmp/proj")
      agent.loaded_sessions.should eq([new_res.session_id])
      updates.any? { |upd| upd.session_update == "user_message_chunk" && upd.content.try(&.text) == "plan" }.should be_true

      # session/close
      session.close_session(forked.session_id)
      agent.closed_sessions.should eq([forked.session_id])
    ensure
      session.close
    end
  end

  it "executes reverse fs/* and terminal/* calls via LocalFSHandler and LocalTerminalManager" do
    client_t, server_t = JSON::RPC::Transports::Memory.pair
    spawn { ACP::Server.new(FullSpecAgent.new).serve(server_t) }

    chunks = [] of String
    client = ACP::Client.new("full", "full")
    session = client.connect_transport(
      client_t,
      fs_handler: ACP::LocalFSHandler.new(writable: true),
      terminal_manager: ACP::LocalTerminalManager.new
    )
    session.on_update do |params|
      if params.update.session_update == "agent_message_chunk"
        if txt = params.update.content.try(&.text)
          chunks << txt
        end
      end
    end

    tmp_dir = File.tempname("acp_fs_spec")
    Dir.mkdir_p(tmp_dir)
    target_file = File.join(tmp_dir, "notes.txt")

    begin
      sess = session.new_session(cwd: tmp_dir)

      # Reverse fs/write_text_file + fs/read_text_file (with line & limit)
      session.prompt(sess.session_id, "fs_test:#{target_file}")
      chunks.join.should eq("line2\nline3")
      File.read(target_file).should eq("line1\nline2\nline3")

      # Reverse terminal/create + wait_for_exit + output + release
      chunks.clear
      session.prompt(sess.session_id, "term_test")
      chunks.join.should eq("code=0 out=hello-from-term")
    ensure
      session.close
      FileUtils.rm_rf(tmp_dir)
    end
  end
end
