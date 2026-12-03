{ ... }: {
  den.aspects.development.agents.codex.homeManager = { lib, self', ... }: {
    programs.codex = {
      enable = true;
      package = self'.packages.codex;
      mutableSettings = true;
    };

    home.file = {
      ".codex/AGENTS.md".source = ./_files/AGENTS.md;
    }
    // import ./_lib/skill-links.nix {
      inherit lib;
      destination = ".agents/skills";
    };
  };
}
