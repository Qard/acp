require "./spec_helper"

private def permission_fixture
  ACP::Protocol::PermissionRequestParams.from_json(<<-JSON)
    {"sessionId":"s1","toolCall":{"toolCallId":"c1","name":"write_file","kind":"edit",
      "title":"Edit draft","locations":[{"path":"/project/boat.cr","line":8}],
      "rawInput":{"path":"/project/boat.cr"},"content":[{"type":"diff",
      "path":"/project/boat.cr","oldText":"draft","newText":"edit"}]},
      "options":[{"kind":"allow_always","optionId":"all","name":"Always"},
                 {"kind":"allow_once","optionId":"once","name":"Allow"},
                 {"kind":"reject_once","optionId":"no","name":"Deny"}]}
    JSON
end

describe "ACP v1 tool updates and permissions" do
  it "retains mixed tool content while still exposing normal message chunks" do
    json = <<-JSON
      {"sessionId":"s1","update":{"sessionUpdate":"tool_call_update","toolCallId":"c1",
      "name":"write_file","content":[{"type":"content","content":{"type":"text","text":"ok"}},
      {"type":"diff","path":"/project/boat.cr","oldText":"draft","newText":"edit"},
      {"type":"terminal","terminalId":"t1"},{"type":"other","extra":3}]}}
      JSON
    params = ACP::Protocol::SessionUpdateParams.from_json(json)
    JSON.parse(params.to_json).should eq(JSON.parse(json))
    params.update.content.should be_nil

    msg = ACP::Protocol::SessionUpdateData.from_json(%({"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"hi"}}))
    msg.content.try(&.text).should eq("hi")
  end

  it "preserves the tool call and scope in a permission request" do
    tool = JSON.parse(permission_fixture.to_json)["toolCall"]?
    tool.should_not be_nil
    tool = tool || fail "missing tool call"
    tool["toolCallId"].as_s.should eq("c1")
    tool["name"].as_s.should eq("write_file")
    tool["rawInput"]["path"].as_s.should eq("/project/boat.cr")
    tool["locations"][0]["line"].as_i.should eq(8)
    tool["content"][0]["newText"].as_s.should eq("edit")
  end

  it "never grants permission by default or chooses a persistent rejection" do
    client = ACP::Client.new("test", "unused")
    client.default_permission_response(permission_fixture).selected?("no").should be_true
    choices = [ACP::Protocol::PermissionOption.new("yes", "allow_once"), ACP::Protocol::PermissionOption.new("never", "reject_always")]
    client.default_permission_response(ACP::Protocol::PermissionRequestParams.new(choices)).cancelled?.should be_true
  end

  it "applies the same default to a live persistent connection" do
    client, server = JSON::RPC::Transports::Memory.pair
    session = ACP::ClientSession.new(client)
    peer = JSON::RPC::Connection.new(server).start
    begin
      result = peer.call(ACP::Protocol::REQUEST_PERMISSION, permission_fixture, timeout: 2.seconds)
      result.selected?("no").should be_true
    ensure
      session.close
      peer.close
    end
  end

  it "does not disable adapter-side permissions in the built-in registry" do
    ACP::Registry.profile("agy").args.should_not contain("--dangerously-skip-permissions")
  end
end

private class ReaderOnly
  include ACP::FSHandler

  def fs_capabilities : ACP::Protocol::FSCapabilities
    ACP::Protocol::FSCapabilities.new(read_text_file: true)
  end

  def read_text_file(params : ACP::Protocol::FSReadTextFileParams) : ACP::Protocol::FSReadTextFileResult
    ACP::Protocol::FSReadTextFileResult.new("unsaved")
  end

  def write_text_file(params : ACP::Protocol::FSWriteTextFileParams) : ACP::Protocol::FSWriteTextFileResult
    ACP::Protocol::FSWriteTextFileResult.new
  end
end

describe ACP::ClientSession do
  it "does not advertise or serve disabled filesystem methods" do
    client, server = JSON::RPC::Transports::Memory.pair
    session = ACP::ClientSession.new(client, fs_handler: ReaderOnly.new)
    peer = JSON::RPC::Connection.new(server).start
    begin
      caps = session.client_capabilities.fs || fail "missing filesystem capability"
      caps.read_text_file?.should be_true
      caps.write_text_file?.should be_false
      read = ACP::Protocol::FSReadTextFileParams.new("s1", "/project/draft")
      peer.call(ACP::Protocol::FS_READ_TEXT_FILE, read, timeout: 2.seconds).content.should eq("unsaved")
      write = ACP::Protocol::FSWriteTextFileParams.new("s1", "/project/draft", "overwritten")
      error = expect_raises(JSON::RPC::RemoteError) do
        peer.call(ACP::Protocol::FS_WRITE_TEXT_FILE, write, timeout: 2.seconds)
      end
      error.code.should eq(JSON::RPC::ErrorCode::METHOD_NOT_FOUND)
    ensure
      session.close
      peer.close
    end
  end
end

describe ACP::LocalFSHandler do
  it "requires opt-in before writing directly to disk" do
    target = File.tempname("acp-read-only")
    begin
      handler = ACP::LocalFSHandler.new
      handler.fs_capabilities.write_text_file?.should be_false
      expect_raises(JSON::RPC::Error) do
        handler.write_text_file(ACP::Protocol::FSWriteTextFileParams.new("s", target, "new"))
      end
      File.exists?(target).should be_false
    ensure
      File.delete?(target)
    end
  end
end

describe "session/update over a live transport" do
  it "delivers the full result array before a subsequent permission decision" do
    client, server = JSON::RPC::Transports::Memory.pair
    session = ACP::ClientSession.new(client)
    peer = JSON::RPC::Connection.new(server).start
    updates = [] of ACP::Protocol::SessionUpdateData
    session.on_update { |params| updates << params.update }
    begin
      peer.notify("session/update", JSON.parse(%({"sessionId":"s1","update":{"sessionUpdate":"tool_call_update","toolCallId":"c1","content":[{"type":"diff","path":"/demo","newText":"after"}]}})))
      peer.call(ACP::Protocol::REQUEST_PERMISSION, permission_fixture, timeout: 2.seconds)
      updates.size.should eq(1)
      updates.first.tool_content.try(&.first.new_text).should eq("after")
    ensure
      session.close
      peer.close
    end
  end
end
