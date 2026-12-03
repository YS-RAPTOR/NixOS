{ ... }: {
  den.aspects.development.mcp.figma.homeManager =
    let
      figma = {
        url = "https://mcp.figma.com/mcp";
      };
    in
    {
      programs.claude-code.mcpServers.figma = figma;
      programs.codex.settings.mcp_servers.figma = figma;
      programs.antigravity-cli.mcpServers.figma = figma;
    };
}
