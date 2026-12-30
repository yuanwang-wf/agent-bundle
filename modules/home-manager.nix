# home-manager module: link the packaged skills and MCP configs into the user's
# home.
#
#   <skillDir>/<skill>              ->  $out/skills/<skill>              (prompt skills, from the bundle)
#   <skillDir>/<name>               ->  <pkg>/<subdir>/<name>            (package skills, per-skill, into entry skillDirs)
#   <skillDir>/<name>               ->  <source>                         (raw source skills, recursive)
#   <pluginDir>/<name>              ->  <source>                         (plugins, linked as-is)
#   .pi/agent/mcp.json              ->  $out/pi/mcp.json                 (when pi enabled + servers)
#   .cursor/mcp.json                ->  $out/cursor/mcp.json             (when cursor enabled + servers)
#   .gemini/config/mcp_config.json  ->  $out/antigravity/mcp_config.json (when antigravity enabled + servers)
#   .config/autolith/mcp.sexp       ->  $out/autolith/mcp.sexp           (when autolith enabled + servers)
#   <otherMcpDir>/mcp.json          ->  $out/<tool>/mcp.json             (extra custom mcpDirs)
#
# Per-skill links, same shape as mics-skills' home.file — they coexist with
# per-file links (flake-prompt) in the same directory. `<skillDir>` and
# `<mcpDir>` come from `programs.agent-bundle.skillDirs` / `.mcpDirs` — one
# per agent harness, same shape as mics-skills' `skillDirs`. Defaults: the
# skills / MCP config parent dirs of the enabled tools. Autolith's MCP file
# is S-expression (`mcp.sexp`), so it is linked via `autolithMcpPath` rather
# than via mcpDirs.
{ lib }:

{ config, pkgs, ... }:
let
  cfg = config.programs.agent-bundle;

  agentBundle = import ../lib { inherit lib; };
  skillsLib = import ../lib/skills.nix { inherit lib; };

  normalizedServers = agentBundle.normalizeServers cfg.mcpServers;

  # Names of the prompt skills, known at eval time — prompt skills link from
  # the bundle's skills tree.
  promptSkillNames = map (p: (skillsLib.renderSkill (skillsLib.evalPrompt p)).name) cfg.prompts;

  bundle = agentBundle.mkAgentBundlePackage {
    inherit pkgs;
    inherit (cfg) prompts;
    mcpServers = cfg.mcpServers;
    tools = cfg.tools;
    name = "agent-bundle";
  };

  hasMcp = t: agentBundle.hasMcp normalizedServers t;

  # Prompt skills: every skillDirs entry gets a per-skill link to the bundle.
  promptLinks = lib.listToAttrs (
    lib.concatMap (
      dir:
      map (
        name:
        lib.nameValuePair "${dir}/${name}" {
          source = "${bundle}/skills/${name}";
        }
      ) promptSkillNames
    ) cfg.skillDirs
  );

  # Package skills link straight from each package's skills tree —
  # per-skill, per-dir, the mics-skills pattern. Each entry points at the
  # subtree holding the skills (e.g. "share/skills/workmux"). An entry can
  # restrict the target dirs with its own `skillDirs`; otherwise the module's
  # skillDirs are used (every enabled tool's skills dir).
  packageLinks = lib.listToAttrs (
    lib.concatMap (
      item:
      lib.concatMap (
        dir:
        map (
          name:
          lib.nameValuePair "${dir}/${name}" {
            source = "${item.package}/${item.subdir}/${name}";
          }
        ) item.names
      ) (if item.skillDirs != null then item.skillDirs else cfg.skillDirs)
    ) cfg.packageSkills
  );

  # Raw source skills link the source dir as-is (recursive) per skill.
  skillSourceLinks = lib.listToAttrs (
    lib.concatMap (
      item:
      lib.concatMap (
        dir:
        [ (lib.nameValuePair "${dir}/${item.name}" {
          source = item.source;
          recursive = true;
        }) ]
      ) (if item.skillDirs != null then item.skillDirs else cfg.skillDirs)
    ) cfg.skillSources
  );

  # Plugins link each plugin root directory straight into pluginDirs (single
  # directory symlink so sibling plugin.json, agents/, docs/ and relative
  # links inside skills stay intact).
  pluginLinks = lib.listToAttrs (
    lib.concatMap (
      item:
      lib.concatMap (
        dir:
        [
          (lib.nameValuePair "${dir}/${item.name}" {
            source = item.source;
          })
        ]
      ) (if item.pluginDirs != null then item.pluginDirs else cfg.pluginDirs)
    ) cfg.plugins
  );

  # Each tool-owned MCP dir gets that tool's rendered config (and filename:
  # Antigravity reads `mcp_config.json`, while Pi and Cursor read `mcp.json`).
  # Extra dirs in `mcpDirs` (e.g. `.claude`) get `mcp.json` from the cleanest
  # available non-Pi config (cursor > pi > antigravity).
  mcpLinkForDir =
    dir:
    if dir == ".pi/agent" then
      lib.optional (lib.elem "pi" cfg.tools && hasMcp "pi") (
        lib.nameValuePair "${dir}/mcp.json" {
          source = "${bundle}/pi/mcp.json";
        }
      )
    else if dir == ".cursor" then
      lib.optional (lib.elem "cursor" cfg.tools && hasMcp "cursor") (
        lib.nameValuePair "${dir}/mcp.json" {
          source = "${bundle}/cursor/mcp.json";
        }
      )
    else if dir == ".gemini/config" then
      lib.optional (lib.elem "antigravity" cfg.tools && hasMcp "antigravity") (
        lib.nameValuePair "${dir}/mcp_config.json" {
          source = "${bundle}/antigravity/mcp_config.json";
        }
      )
    else if lib.elem "cursor" cfg.tools && hasMcp "cursor" then
      [
        (lib.nameValuePair "${dir}/mcp.json" {
          source = "${bundle}/cursor/mcp.json";
        })
      ]
    else if lib.elem "pi" cfg.tools && hasMcp "pi" then
      [
        (lib.nameValuePair "${dir}/mcp.json" {
          source = "${bundle}/pi/mcp.json";
        })
      ]
    else if lib.elem "antigravity" cfg.tools && hasMcp "antigravity" then
      [
        (lib.nameValuePair "${dir}/mcp.json" {
          source = "${bundle}/antigravity/mcp_config.json";
        })
      ]
    else
      [ ];

  mcpLinks =
    lib.listToAttrs (lib.concatMap mcpLinkForDir (lib.unique cfg.mcpDirs))
    // lib.optionalAttrs (lib.elem "autolith" cfg.tools && hasMcp "autolith") {
      ${cfg.autolithMcpPath} = {
        source = "${bundle}/autolith/mcp.sexp";
      };
    };

  links = lib.mkMerge [
    promptLinks
    packageLinks
    skillSourceLinks
    pluginLinks
    mcpLinks
  ];
in
{
  options.programs.agent-bundle = {
    enable = lib.mkEnableOption "agent-bundle: package skills and MCP servers for pi, cursor, antigravity, and autolith";

    tools = lib.mkOption {
      type = lib.types.listOf (
        lib.types.enum [
          "pi"
          "cursor"
          "antigravity"
          "autolith"
        ]
      );
      default = [
        "pi"
        "cursor"
      ];
      description = ''
        Which agent tools to render MCP configs for and that skills are meant
        for. `pi`/`cursor` get `mcp.json`; `antigravity` gets `mcp_config.json`;
        `autolith` gets `mcp.sexp`.
      '';
    };

    mcpDirs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # Default: the MCP config parent dirs of the JSON-shaped enabled tools.
      # Autolith is excluded — it uses `autolithMcpPath` (`mcp.sexp`).
      default =
        lib.optionals (lib.elem "pi" config.programs.agent-bundle.tools) [ ".pi/agent" ]
        ++ lib.optionals (lib.elem "cursor" config.programs.agent-bundle.tools) [ ".cursor" ]
        ++ lib.optionals (lib.elem "antigravity" config.programs.agent-bundle.tools) [ ".gemini/config" ];
      example = lib.literalExpression ''
        [ ".pi/agent" ".cursor" ".gemini/config" ".claude" ]
      '';
      description = ''
        Directories (relative to `$HOME`) into which each JSON tool's MCP
        config is symlinked (`mcp_config.json` for `.gemini/config`, `mcp.json`
        for all others). One entry per agent harness, same shape as
        mics-skills' `skillDirs`. Default: the MCP parent dirs of the enabled
        JSON tools (`.pi/agent` for pi, `.cursor` for cursor, `.gemini/config`
        for antigravity). Autolith is not included here — see `autolithMcpPath`.
      '';
    };

    autolithMcpPath = lib.mkOption {
      type = lib.types.str;
      default = ".config/autolith/mcp.sexp";
      description = ''
        Home-relative path for Autolith's MCP config when `autolith` is in
        `tools`. Autolith reads S-expressions from this file
        (`''${XDG_CONFIG_HOME:-~/.config}/autolith/mcp.sexp`).
      '';
    };

    skillDirs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # Default: the skills dirs of the enabled tools.
      default =
        lib.optionals (lib.elem "pi" config.programs.agent-bundle.tools) [ ".pi/agent/skills" ]
        ++ lib.optionals (lib.elem "cursor" config.programs.agent-bundle.tools) [ ".cursor/skills" ]
        ++ lib.optionals (lib.elem "antigravity" config.programs.agent-bundle.tools) [
          ".gemini/config/skills"
        ]
        ++ lib.optionals (lib.elem "autolith" config.programs.agent-bundle.tools) [
          ".config/autolith/skills"
        ];
      example = lib.literalExpression ''
        [ ".claude/skills" ".pi/agent/skills" ".gemini/config/skills" ".config/autolith/skills" ]
      '';
      description = ''
        Directories (relative to `$HOME`) into which the packaged skills are
        symlinked. One entry per agent harness, the same shape as mics-skills'
        `skillDirs`. Default: the skills dirs of the enabled tools
        (including `.config/autolith/skills` when autolith is enabled).
      '';
    };

    packageSkills = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options = {
          package = lib.mkOption {
            type = lib.types.package;
            description = "Package whose skills tree is linked.";
          };
          subdir = lib.mkOption {
            type = lib.types.str;
            example = "share/skills/workmux";
            description = "Directory inside the package holding the skills (e.g. \"share/skills/workmux\"); the link is <package>/<subdir>/<name>.";
          };
          names = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            description = "Skills to link; each must exist at <package>/<subdir>/<name>.";
          };
          skillDirs = lib.mkOption {
            type = lib.types.nullOr (lib.types.listOf lib.types.str);
            default = null;
            example = lib.literalExpression ''[ ".pi/agent/skills" ]'';
            description = "Directories to link this package's skills into; defaults to the module's skillDirs (every enabled tool's skills dir).";
          };
        };
      });
      default = [ ];
      example = lib.literalExpression ''
        [
          {
            package = pkgs.llm-agents.open-code-review;
            subdir = "share/skills/open-code-review";
            names = [ "open-code-review" "open-code-review-delegate" ];
            # Omit to link into every enabled tool's skills dir:
            # skillDirs = [ ".pi/agent/skills" ];
          }
        ]
      '';
      description = ''
        Packages whose skills are symlinked into skillDirs (per-skill links,
        same pattern as mics-skills). Each entry names the package, its skills
        subtree and the skills to link; `<name>` must exist at
        `<package>/<subdir>/<name>` — a missing skill fails the home-manager
        activation. Every entry links into the module's skillDirs unless the
        entry sets its own `skillDirs`, restricting the target dirs.
      '';
    };

    skillSources = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options = {
          name = lib.mkOption {
            type = lib.types.str;
            description = "Skill name; links as <skillDir>/<name>.";
          };
          source = lib.mkOption {
            type = lib.types.path;
            description = "Path to a skill directory (must contain SKILL.md), linked recursively as-is.";
          };
          skillDirs = lib.mkOption {
            type = lib.types.nullOr (lib.types.listOf lib.types.str);
            default = null;
            example = lib.literalExpression ''[ ".cursor/skills" ]'';
            description = "Directories to link this skill source into; defaults to the module's skillDirs.";
          };
        };
      });
      default = [ ];
      example = lib.literalExpression ''
        [
          {
            name = "caveman";
            source = inputs.claude-prompts + /skills/caveman;
            skillDirs = [ ".cursor/skills" ];
          }
        ]
      '';
      description = ''
        Raw skill source trees, linked recursively per skill — the whole tree
        goes out as-is (same shape as a hand-rolled per-dir recursive link).
        An entry can restrict the target dirs with its own skillDirs;
        defaults to the module's skillDirs.
      '';
    };

    pluginDirs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # Default: the plugin dirs of enabled tools that support directory plugins.
      default = lib.optionals (lib.elem "antigravity" config.programs.agent-bundle.tools) [
        ".gemini/config/plugins"
      ];
      example = lib.literalExpression ''
        [ ".gemini/config/plugins" ]
      '';
      description = ''
        Directories (relative to `$HOME`) into which plugins are symlinked
        (`<pluginDir>/<name>`). Default: `.gemini/config/plugins` when
        `antigravity` is enabled in `tools`.
      '';
    };

    plugins = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Plugin directory name; links as `<pluginDir>/<name>`.";
            };
            source = lib.mkOption {
              type = lib.types.path;
              description = "Path to a plugin directory (containing `plugin.json` or `.antigravity-plugin/plugin.json`), linked as-is.";
            };
            pluginDirs = lib.mkOption {
              type = lib.types.nullOr (lib.types.listOf lib.types.str);
              default = null;
              example = lib.literalExpression ''[ ".gemini/config/plugins" ]'';
              description = "Directories to link this plugin into; defaults to the module's `pluginDirs`.";
            };
          };
        }
      );
      default = [ ];
      example = lib.literalExpression ''
        [
          {
            name = "pstack";
            source = inputs.pstack-all + /harness/pstack/antigravity;
          }
        ]
      '';
      description = ''
        Plugin directories linked as-is into `pluginDirs` (`<pluginDir>/<name>`).
        Use this for harness plugins bundling `plugin.json`, `skills/`,
        `agents/`, `rules/`, `hooks.json`, `mcp_config.json`, or shared docs.
        An entry can restrict or override target dirs with its own `pluginDirs`;
        defaults to the module's `pluginDirs`.
      '';
    };

    prompts = lib.mkOption {
      type = lib.types.listOf lib.types.raw;
      default = [ ];
      example = lib.literalExpression ''
        [
          {
            type = "skill";
            name = "code-review";
            description = "Review code.";
            body = "…";
          }
        ]
      '';
      description = ''
        Skill attrsets, or functions applied to default args (same ergonomic
        as flake-prompt). Only skills are rendered: instructions, commands and
        agents are not packaged — they are rejected at eval time.
      '';
    };

    mcpServers = lib.mkOption {
      type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
      default = { };
      example = lib.literalExpression ''
        {
          Amplitude = {
            type = "http";
            url = "https://mcp.amplitude.com/mcp";
          };
        }
      '';
      description = ''
        MCP servers written to each enabled tool's MCP config (`mcp.json` for
        pi/cursor, `mcp_config.json` for antigravity, `mcp.sexp` for autolith).
        Keys must match [A-Za-z0-9_-]+; each enabled server needs `command`
        (stdio) or `url` (HTTP). Optional fields (defaults shown):
        enable=true, enabled=true, type=null, command=null, args=[], env={},
        headers={}, cwd=null, url=null, oauth={}, timeout=null, exposure=null,
        toolExposure={}, description=null, packages=[], approval=null
        (autolith: defaults to `:prompt`; also `:read-only`, `:allow`, `:deny`).
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    home.file = links;
  };
}
