{ ... }: {
  den.aspects.development.mcp.clients.homeManager =
    { lib, self', ... }:
    let
      executor = {
        command = lib.getExe self'.packages.executor;
        args = [ "mcp" ];
      };
    in
    {
      programs.claude-code.mcpServers.executor = executor;
      programs.codex.settings.mcp_servers.executor = executor;
      programs.antigravity-cli.mcpServers.executor = executor;
    };
}
