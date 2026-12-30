{
  description = "Package AI-agent skills and MCP servers once, link them into pi, Cursor, Antigravity, and Autolith";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Used only by the flake checks; core outputs do not depend on it.
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
    }:
    let
      lib = nixpkgs.lib;

      agentBundleLib = import ./lib { inherit lib; };

      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      eachSystem = f: lib.genAttrs systems (system: f system nixpkgs.legacyPackages.${system});

      # A fake package whose skills live in share/skills, so the package-skill
      # copy path can be exercised without a real upstream package.
      fakePkg =
        pkgs:
        pkgs.runCommandLocal "fake-skill-pkg" { } ''
          mkdir -p "$out/share/skills/cat/cat-one"
          echo "---\nname: cat-one\ndescription: Fake.\n---\n\n# Body\n" > "$out/share/skills/cat/cat-one/SKILL.md"
          mkdir -p "$out/share/skills/cat/cat-two"
          echo "---\nname: cat-two\ndescription: Fake2.\n---\n\n# Body\n" > "$out/share/skills/cat/cat-two/SKILL.md"
        '';

      fakePlugin =
        pkgs:
        pkgs.runCommandLocal "fake-plugin" { } ''
          mkdir -p "$out/skills/demo" "$out/agents"
          echo '{"name":"demo"}' > "$out/plugin.json"
          echo "---\nname: demo\ndescription: Demo.\n---\n\n# Body\n" > "$out/skills/demo/SKILL.md"
          echo "---\nname: helper\ndescription: Helper.\n---\n\n# Helper\n" > "$out/agents/helper.md"
        '';

      mkBundle = {
        prompts = [
          {
            type = "skill";
            name = "example-skill";
            description = "An example skill shipped by the bundle.";
            body = "Do the example thing.\n";
          }
        ];
        mcpServers = {
          docs = {
            url = "https://example.com/mcp";
            exposure = "deferred";
            timeout = 30;
            headers = {
              Authorization = "Bearer \${DOCS_TOKEN}";
            };
          };
          local = {
            command = "/bin/echo";
          };
          disabled-one = {
            command = "/bin/false";
            enabled = false;
          };
        };
      };
    in
    {
      lib = {
        mkAgentBundlePackage = pkgs: args: agentBundleLib.mkAgentBundlePackage ({ inherit pkgs; } // args);
        inherit
          (agentBundleLib)
          normalizeServers
          validateServers
          hasMcp
          evalPrompt
          renderSkill
          parseMarkdownDoc
          promptFromMarkdown
          skillFromDir
          degradeToSkill
          autolithProcessEnvironment
          ;
      };

      homeManagerModules = {
        default = import ./modules/home-manager.nix { inherit lib; };
        agent-bundle = import ./modules/home-manager.nix { inherit lib; };
      };

      checks = eachSystem (
        system: pkgs:
        let
          pkg = agentBundleLib.mkAgentBundlePackage (
            mkBundle // {
              inherit pkgs;
              name = "agent-bundle-check";
              tools = [
                "pi"
                "cursor"
                "antigravity"
              ];
            }
          );
        in
        let
          failures = import ./tests/unit.nix {
            inherit lib;
            agentBundle = agentBundleLib;
          };
        in
        {
          unit =
            if failures == [ ] then
              pkgs.runCommandLocal "agent-bundle-unit-tests" { } "touch $out"
            else
              throw "agent-bundle unit tests failed:\n${
                lib.concatMapStringsSep "\n" (
                  t: "- ${t.name}: expected ${builtins.toJSON t.expected}, got ${builtins.toJSON t.result}"
                ) failures
              }";

          bundle-layout = pkgs.runCommandLocal "agent-bundle-check" { } ''
            test -f ${pkg}/pi/mcp.json
            test -f ${pkg}/cursor/mcp.json
            test -f ${pkg}/antigravity/mcp_config.json
            test -f ${pkg}/skills/example-skill/SKILL.md
            grep -Fq '${"$"}{env:DOCS_TOKEN}' ${pkg}/cursor/mcp.json
            ! grep -Fq '${"$"}{env:DOCS_TOKEN}' ${pkg}/antigravity/mcp_config.json
            ! grep -Fq '"exposure"' ${pkg}/antigravity/mcp_config.json
            ! grep -Fq '"timeout"' ${pkg}/antigravity/mcp_config.json
            ! grep -Fq '"disabled-one"' ${pkg}/antigravity/mcp_config.json
            grep -Fq '"disabled-one"' ${pkg}/pi/mcp.json
            touch $out
          '';

          # Autolith-only: mcp.sexp shape. Whole-value `$NAME` env refs become
          # Autolith's `("KEY" :environment "NAME")`; mixed literals stay strings.
          autolith-layout =
            let
              alPkg = agentBundleLib.mkAgentBundlePackage {
                inherit pkgs;
                name = "agent-bundle-autolith-check";
                tools = [ "autolith" ];
                prompts = mkBundle.prompts;
                mcpServers = {
                  docs = {
                    url = "https://example.com/mcp";
                    headers.Authorization = "$DOCS_TOKEN";
                    timeout = 30;
                  };
                  local = {
                    command = "/bin/echo";
                    args = [ "--stdio" ];
                    env.SERVICE_TOKEN = "$AUTOLITH_SERVICE_TOKEN";
                  };
                  disabled-one = {
                    command = "/bin/false";
                    enabled = false;
                  };
                };
              };
            in
            pkgs.runCommandLocal "agent-bundle-autolith-check" { } ''
              test -f ${alPkg}/autolith/mcp.sexp
              test ! -e ${alPkg}/pi/mcp.json
              test ! -e ${alPkg}/cursor/mcp.json
              test ! -e ${alPkg}/antigravity/mcp_config.json
              grep -q '(:version 1' ${alPkg}/autolith/mcp.sexp
              # :servers must wrap entries in an outer list ((…) (…)).
              grep -q ':servers$' ${alPkg}/autolith/mcp.sexp || grep -q ':servers (' ${alPkg}/autolith/mcp.sexp
              grep -q '(:name "docs"' ${alPkg}/autolith/mcp.sexp
              grep -q ':environment "DOCS_TOKEN"' ${alPkg}/autolith/mcp.sexp
              grep -q ':tool-timeout-seconds 30' ${alPkg}/autolith/mcp.sexp
              grep -q '(:name "local"' ${alPkg}/autolith/mcp.sexp
              grep -q ':type :stdio' ${alPkg}/autolith/mcp.sexp
              grep -q ':environment "AUTOLITH_SERVICE_TOKEN"' ${alPkg}/autolith/mcp.sexp
              ! grep -q 'disabled-one' ${alPkg}/autolith/mcp.sexp
              # Two server plists, one outer list — closing should be ))) not )).
              tail -1 ${alPkg}/autolith/mcp.sexp | grep -q ')))'
              # Literals must use :environment SOURCE, never ("KEY" "literal").
              ! grep -E '\("[^"]+" "[^"]+"\)' ${alPkg}/autolith/mcp.sexp
              test -f ${alPkg}/skills/example-skill/SKILL.md
              touch $out
            '';

          hm-defaults =
            let
              hmConfig = home-manager.lib.homeManagerConfiguration {
                inherit pkgs;
                modules = [
                  self.homeManagerModules.default
                  {
                    home = {
                      username = "test";
                      homeDirectory = "/home/test";
                      stateVersion = "25.05";
                    };
                    programs.agent-bundle = mkBundle // {
                      enable = true;
                      tools = [
                        "pi"
                        "antigravity"
                      ];
                      plugins = [
                        {
                          name = "demo";
                          source = fakePlugin pkgs;
                        }
                      ];
                    };
                  }
                ];
              };
              files = hmConfig.config.home.file;
            in
            assert files ? ".pi/agent/skills/example-skill";
            assert files ? ".gemini/config/skills/example-skill";
            assert !(files ? ".cursor/skills/example-skill");
            assert files ? ".gemini/config/plugins/demo";
            assert files.".gemini/config/plugins/demo".source == fakePlugin pkgs;
            assert !(files.".gemini/config/plugins/demo".recursive or false);
            assert !(files ? ".pi/agent/plugins/demo");
            assert !(files ? ".cursor/plugins/demo");
            assert files ? ".pi/agent/mcp.json";
            assert lib.hasSuffix "/pi/mcp.json" files.".pi/agent/mcp.json".source;
            assert files ? ".gemini/config/mcp_config.json";
            assert lib.hasSuffix "/antigravity/mcp_config.json" files.".gemini/config/mcp_config.json".source;
            assert !(files ? ".cursor/mcp.json");
            pkgs.runCommandLocal "agent-bundle-hm-defaults" { } "touch $out";

          hm-eval =
            let
              hmConfig = home-manager.lib.homeManagerConfiguration {
                inherit pkgs;
                modules = [
                  self.homeManagerModules.default
                  {
                    home = {
                      username = "test";
                      homeDirectory = "/home/test";
                      stateVersion = "25.05";
                    };
                    programs.agent-bundle = mkBundle // {
                      enable = true;
                      tools = [
                        "pi"
                        "cursor"
                        "antigravity"
                        "autolith"
                      ];
                      skillDirs = [
                        ".pi/agent/skills"
                        ".cursor/skills"
                        ".gemini/config/skills"
                        ".claude/skills"
                        ".config/autolith/skills"
                      ];
                      skillSources = [
                        {
                          name = "cat-raw";
                          # Scoped to the pi dir…
                          source = "${fakePkg pkgs}/share/skills/cat";
                          skillDirs = [ ".pi/agent/skills" ];
                        }
                      ];
                      packageSkills = [
                        {
                          # Restricted to the pi skills dir…
                          package = (fakePkg pkgs);
                          subdir = "share/skills/cat";
                          names = [
                            "cat-one"
                            "cat-two"
                          ];
                          skillDirs = [ ".pi/agent/skills" ];
                        }
                      ];
                      pluginDirs = [
                        ".gemini/config/plugins"
                        ".custom/plugins"
                      ];
                      plugins = [
                        {
                          name = "demo-all";
                          source = fakePlugin pkgs;
                        }
                        {
                          name = "demo-scoped";
                          source = fakePlugin pkgs;
                          pluginDirs = [ ".gemini/config/plugins" ];
                        }
                      ];
                      # mcpDirs are independent of tools: a dir that no tool
                      # owns is still linked, as is a tool's own parent dir.
                      # Autolith uses autolithMcpPath (mcp.sexp), not mcpDirs.
                      mcpDirs = [
                        ".pi/agent"
                        ".cursor"
                        ".gemini/config"
                        ".claude"
                      ];
                    };
                  }
                ];
              };
              files = hmConfig.config.home.file;
            in
            # Per-skill links (mics-skills shape). The package skill is scoped
            # to the pi dir: no cursor/claude/antigravity links for it.
            assert files ? ".pi/agent/skills/example-skill";
            assert files ? ".gemini/config/skills/example-skill";
            assert files ? ".config/autolith/skills/example-skill";
            assert lib.hasPrefix "/nix/store" files.".pi/agent/skills/example-skill".source;
            assert files ? ".pi/agent/skills/cat-one";
            assert files.".pi/agent/skills/cat-one".source == "${fakePkg pkgs}/share/skills/cat/cat-one";
            assert !(files ? ".cursor/skills/cat-one");
            assert !(files ? ".cursor/skills/cat-two");
            assert !(files ? ".gemini/config/skills/cat-one");
            assert !(files ? ".claude/skills/cat-one");
            assert files ? ".pi/agent/skills/cat-raw";
            assert files.".pi/agent/skills/cat-raw".recursive;
            assert !(files ? ".cursor/skills/cat-raw");
            assert !(files ? ".gemini/config/skills/cat-raw");
            assert !(files ? ".claude/skills/cat-raw");
            assert files ? ".gemini/config/plugins/demo-all";
            assert files ? ".custom/plugins/demo-all";
            assert files ? ".gemini/config/plugins/demo-scoped";
            assert !(files ? ".custom/plugins/demo-scoped");
            assert files ? ".pi/agent/mcp.json";
            assert lib.hasSuffix "/pi/mcp.json" files.".pi/agent/mcp.json".source;
            assert files ? ".cursor/mcp.json";
            assert lib.hasSuffix "/cursor/mcp.json" files.".cursor/mcp.json".source;
            assert files ? ".gemini/config/mcp_config.json";
            assert lib.hasSuffix "/antigravity/mcp_config.json" files.".gemini/config/mcp_config.json".source;
            assert !(files ? ".gemini/config/mcp.json");
            assert files ? ".claude/mcp.json";
            assert files ? ".config/autolith/mcp.sexp";
            assert lib.hasSuffix "/autolith/mcp.sexp" files.".config/autolith/mcp.sexp".source;
            pkgs.runCommandLocal "agent-bundle-hm-eval" { } "touch $out";
        }
      );

      formatter = eachSystem (_: pkgs: pkgs.nixfmt-rfc-style);
    };
}
