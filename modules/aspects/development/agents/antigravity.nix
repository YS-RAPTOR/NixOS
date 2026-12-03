{ ... }: {
  den.aspects.development.agents.antigravity.homeManager = { lib, self', ... }: {
    programs.antigravity-cli = {
      enable = true;
      package = self'.packages.antigravity-cli;
      mutableSettings = true;
      context.AGENTS = ./_files/AGENTS.md;
    };

    home.file = import ./_lib/skill-links.nix {
      inherit lib;
      destination = ".gemini/config/skills";
    };
  };
}
