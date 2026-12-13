require "mutex"
require "json-rpc"
require "./version"
require "./types"
require "./protocol"
require "./session"
require "./agent"

module ACP
  # Agent Client Protocol (ACP) JSON-RPC 2.0 server hosting an `ACP::Agent`.
  #
  # Backed by `JSON::RPC::Connection` so the agent can stream `session/update`
  # notifications and issue reverse `session/request_permission` requests while
  # handling `session/prompt`.
  class Server
    getter agent : Agent

    @next_session_id = Atomic(Int64).new(0_i64)

    def initialize(@agent : Agent)
    end

    # Serves ACP JSON-RPC 2.0 traffic over any `JSON::RPC::Transport` until EOF or close.
    def serve(transport : JSON::RPC::Transport) : Nil
      conn = JSON::RPC::Connection.new(transport)
      sessions = Hash(String, Session).new
      sessions_mutex = Mutex.new

      conn.handle(Protocol::INITIALIZE) do |params|
        @agent.on_initialize(params)
      end

      conn.handle(Protocol::SESSION_NEW) do |params|
        session_id = "sess-#{@next_session_id.add(1_i64) + 1_i64}"
        session = Session.new(
          id: session_id,
          cwd: params.cwd,
          connection: conn,
          mcp_servers: params.mcp_servers,
          model: params.model
        )
        sessions_mutex.synchronize { sessions[session_id] = session }
        @agent.on_session_new(session)
        Protocol::SessionNewResult.new(session_id: session_id)
      end

      conn.handle(Protocol::SESSION_PROMPT) do |params|
        session = sessions_mutex.synchronize { sessions[params.session_id]? }
        unless session
          raise JSON::RPC::InvalidParamsError.new("Unknown ACP session: #{params.session_id}")
        end

        session.reset_cancellation
        outcome = @agent.prompt(session, params.prompt)
        stop_reason = outcome.is_a?(StopReason) ? outcome.to_wire : outcome
        Protocol::SessionPromptResult.new(stop_reason: stop_reason)
      end

      conn.on(Protocol::SESSION_CANCEL) do |params|
        if session = sessions_mutex.synchronize { sessions[params.session_id]? }
          session.cancel
          @agent.on_cancel(session)
        end
      end

      conn.run
    ensure
      transport.close
    end

    # Serves ACP JSON-RPC 2.0 traffic over newline-delimited `IO` streams (defaults to stdio).
    def run_stdio(input : IO = STDIN, output : IO = STDOUT) : Nil
      serve(JSON::RPC::Transports::Line.new(input, output))
    end
  end
end
