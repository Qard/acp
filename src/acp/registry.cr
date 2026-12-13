require "./types"

module ACP
  # Discovers locally available Agent Client Protocol (ACP) adapters:
  # Codex (`codex-acp` / `npx -y @agentclientprotocol/codex-acp`),
  # Claude (`claude-agent-acp` / `npx -y @agentclientprotocol/claude-agent-acp`),
  # Antigravity (`agy acp --stdio`), and custom ACP commands.
  module Registry
    def self.profiles(
      custom_command : String = "",
      custom_args : String = "",
      *,
      env_prefix : String? = nil,
    ) : Hash(String, AgentProfile)
      npx_bin = Process.find_executable("npx")
      {
        "codex"  => npm_profile("codex", "Codex", "CODEX_ACP_BIN", "codex-acp", "@agentclientprotocol/codex-acp", npx_bin, env_prefix),
        "claude" => npm_profile("claude", "Claude", "CLAUDE_ACP_BIN", "claude-agent-acp", "@agentclientprotocol/claude-agent-acp", npx_bin, env_prefix),
        "agy"    => agy_profile(env_prefix),
        "custom" => custom_profile(custom_command, custom_args, env_prefix),
      }
    end

    private def self.npm_profile(
      id : String,
      label : String,
      env_name : String,
      binary : String,
      pkg : String,
      npx_bin : String?,
      env_prefix : String?,
    ) : AgentProfile
      local_bin = env_var(env_name, env_prefix) || Process.find_executable(binary)
      cmd, args, note = if local_bin && !local_bin.empty?
                          {local_bin, [] of String, "Local #{binary} binary"}
                        elsif npx_bin
                          {npx_bin, ["-y", pkg], "Via npx #{pkg}"}
                        else
                          {nil, [] of String, "Install #{pkg} or Node/npx"}
                        end

      AgentProfile.new(id: id, label: label, command: cmd, args: args, ready: !cmd.nil?, note: note)
    end

    private def self.agy_profile(env_prefix : String?) : AgentProfile
      agy_bin = env_var("AGY_BIN", env_prefix) || Process.find_executable("agy")
      AgentProfile.new(
        id: "agy",
        label: "Agy",
        command: agy_bin,
        args: ["acp", "--stdio", "--dangerously-skip-permissions"],
        ready: !agy_bin.nil?,
        note: agy_bin ? "Local Antigravity / Gemini ACP server" : "Install `agy` CLI"
      )
    end

    private def self.custom_profile(custom_command : String, custom_args : String, env_prefix : String?) : AgentProfile
      cust_cmd = custom_command.strip.empty? ? (env_var("ACP_COMMAND", env_prefix) || "").strip : custom_command.strip
      cust_arg_str = custom_args.strip.empty? ? (env_var("ACP_ARGS", env_prefix) || "").strip : custom_args.strip
      cust_args = cust_arg_str.split(/\s+/, remove_empty: true)
      cust_ready = !cust_cmd.empty? && (File.exists?(cust_cmd) || !Process.find_executable(cust_cmd).nil?)

      AgentProfile.new(
        id: "custom",
        label: "Custom",
        command: cust_cmd.empty? ? nil : cust_cmd,
        args: cust_args,
        ready: cust_ready,
        note: cust_ready ? "Custom ACP command: #{cust_cmd}" : "Set Custom ACP Command"
      )
    end

    def self.profile(
      agent_id : String,
      custom_command : String = "",
      custom_args : String = "",
      *,
      env_prefix : String? = nil,
    ) : AgentProfile
      profs = profiles(custom_command, custom_args, env_prefix: env_prefix)
      key = case agent_id.downcase.strip
            when "openai"                then "codex"
            when "anthropic"             then "claude"
            when "antigravity", "gemini" then "agy"
            else                              agent_id.downcase.strip
            end
      profs[key]? || profs["codex"]
    end

    private def self.env_var(name : String, prefix : String?) : String?
      if p = prefix
        if val = ENV["#{p}_#{name}"]?
          return val unless val.strip.empty?
        end
      end
      if val = ENV[name]?
        return val unless val.strip.empty?
      end
      nil
    end
  end
end
