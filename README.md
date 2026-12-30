# agent-bundle

Package AI-agent **skills** and **MCP servers** once, and link the result
into **pi**, **Cursor**, **Antigravity**, and **Autolith** — declaratively,
through Home Manager.

This is a standalone repo. It renders skills with a small internal engine
instead of depending on flake-prompt, and renders MCP configs with a small
internal renderer instead of depending on pi-flake (the pieces that need
tool-specific knowledge are exactly the tools this repo packages).
If you already use flake-prompt or pi-flake, their path is unchanged — this
repo coexists; it just does the multi-harness slice in one package.

A bundle is a derivation with this tree (prompt skills only — package skills are linked directly from their packages):

```
$out/
  skills/<name>/SKILL.md                 (+ extra files)
  pi/mcp.json                            (when any pi mcpServers are enabled)
  cursor/mcp.json                        (when any cursor mcpServers are enabled)
  antigravity/mcp_config.json            (when any antigravity mcpServers are enabled)
  autolith/mcp.sexp                      (when any autolith mcpServers are enabled)
```

The module links the prompt skills from the bundle's tree, each package skill
straight from the package's `share/skills` tree, and each raw source skill
straight from the source dir — per-skill links, the same shape mics-skills
uses — into whatever `skillDirs` (or each entry's own `skillDirs`) points at.

## Use it

```nix
# flake.nix
{
  inputs.agent-bundle.url = "github:yuanwang-wf/agent-bundle";
  # …
}
```

```nix
# home-manager
imports = [ inputs.agent-bundle.homeManagerModules.default ];

programs.agent-bundle = {
  enable = true;
  # Default: the skills dirs of the enabled `tools`. Replace/augment with:
  # skillDirs = [ ".pi/agent/skills" ".cursor/skills" ".config/autolith/skills" ];
  # mcpDirs = [ ".pi/agent" ".cursor" ];  # JSON tools only
  # Autolith MCP lands at autolithMcpPath (default ".config/autolith/mcp.sexp")

  prompts = [
    {
      type = "skill";
      name = "code-review";
      description = "Review code against the project style.";
      body = "…";
      files."references/checklist.md".source = ./references/checklist.md;
    }
    # Functions work too; call them with default args:
    # (import ./prompts/commit-style.nix) { scope = "api"; }
  ];

  # Or take skills straight from packages — point at the subtree holding the
  # skills and name the ones to link. Skills link into every skillDirs entry
  # unless the entry sets its own skillDirs, restricting the target dirs:
  packageSkills = [
    {
      package = pkgs.llm-agents.open-code-review;
      subdir = "share/skills/open-code-review";
      names = [ "open-code-review" "open-code-review-delegate" ];
      skillDirs = [ ".pi/agent/skills" ];  # restrict to pi
    }
    {
      package = pkgs.llm-agents.workmux;
      subdir = "share/skills/workmux";
      names = [ "workmux" "worktree" ];
    }
  ];

  # Raw source skills — the whole tree linked as-is, scoped the same way:
  skillSources = [
    {
      name = "emacs-skills";
      source = inputs.emacs-skills + /skills;
      skillDirs = [ ".cursor/skills" ];
    }
  ];

  # Harness plugins (plugin.json + skills/ + agents/ + rules/ + hooks.json +
  # mcp_config.json) — linked as-is into pluginDirs (default:
  # `.gemini/config/plugins` when `antigravity` is enabled):
  plugins = [
    {
      name = "pstack";
      source = inputs.pstack-all + /harness/pstack/antigravity;
    }
  ];

  mcpServers = {
    Amplitude = {
      type = "http";
      url = "https://mcp.amplitude.com/mcp";
    };
    docs = {
      url = "https://example.com/mcp";
      # Whole-value `$NAME` / `${NAME}`:
      #   pi: kept as `$NAME`
      #   cursor: rewritten to `${env:NAME}`
      #   antigravity: kept literal
      #   autolith: rewritten to ("Authorization" :environment "DOCS_TOKEN")
      headers.Authorization = "$DOCS_TOKEN";
    };
  };
}
```

Home Manager then links each prompt skill per-skill from the bundle tree,
each package skill per-skill from the package, and each tool-owned MCP
config for every `mcpDirs` entry. Autolith gets `<autolithMcpPath>`
(`mcp.sexp`). Links are `<skillDir>/<name>` per `skillDirs` entry — they
coexist with per-file links (e.g. flake-prompt) in the same directories.

```nix
programs.agent-bundle = {
  tools = [ "pi" "cursor" "antigravity" "autolith" ];
  skillDirs = [
    ".pi/agent/skills"
    ".cursor/skills"
    ".claude/skills"
    ".config/autolith/skills"
  ];
  mcpDirs = [
    ".pi/agent"
    ".cursor"
    ".claude"
  ];
  # autolithMcpPath = ".config/autolith/mcp.sexp";  # default
};
```

## What is packaged — and what is not

- **Skills** are rendered as `SKILL.md` (JSON-scalar frontmatter:
  `name`, `description`, optional `disable-model-invocation`, plus any
  `extraFrontmatter`) — one shared tree, linked into whatever `skillDirs`
  points at. Extra files are copied next to `SKILL.md`. Autolith accepts
  the same Agent Skills `SKILL.md` format under `~/.config/autolith/skills/`.
- **MCP servers** are rendered per tool. Pi keeps its exposure keys and
  `$NAME` env interpolation (`pi/mcp.json`); Cursor gets the same servers
  minus Pi-only keys, with `$NAME` rewritten to `${env:NAME}`
  (`cursor/mcp.json`); Antigravity gets the enabled servers minus Pi-only and
  unsupported keys with literal values (`antigravity/mcp_config.json`, linked
  into `~/.gemini/config/mcp_config.json`); Autolith gets an S-expression
  `mcp.sexp` (`:version 1 :servers …`), with whole-value `$NAME` / `${NAME}`
  rewritten to `("KEY" :environment "NAME")`. Servers with `enabled = false`
  stay listed for Pi but keep disconnected; Cursor, Antigravity, and Autolith
  skip them entirely.
- **Not packaged**: instructions, commands, and agents. They are rejected
  at eval time with an explicit error — use flake-prompt for those.
- Package skills (`packageSkills`) are linked per-skill from each package's
  skills subtree — they are not copied into the bundle. A name shared with a
  `prompts` skill fails the build with an explicit message; a missing skill
  fails the home-manager activation.
- Raw source skills (`skillSources`) are linked recursively from a source
  directory as-is — the whole tree goes out (e.g. a whole `skills/` dir of
  upstream Emacs skills) — same per-entry `skillDirs` scope as package
  skills.
- Plugins (`plugins`) link a plugin directory as-is into `pluginDirs`
  (`<pluginDir>/<name>`, defaulting to `.gemini/config/plugins` when
  `antigravity` is enabled) so manifests, skills, agents, hooks, rules, and
  relative docs paths stay intact.
- Skills with the same name are rejected (duplicate).
- Skill file paths must be relative and must not contain `..`.

## mcpServers

| Field | Type | Default | Notes |
|---|---|---|---|
| `enable` | bool | `true` | `false` omits the server entirely |
| `enabled` | bool | `true` | `false`: listed but disconnected (Pi only) |
| `type` | null/`"stdio"`/`"http"`/`"streamable-http"` | `null` | inferred from `command`/`url` |
| `command` | str/package | `null` | stdio; required unless `url` set |
| `args` | list of str/package | `[]` | Autolith: `:arguments` |
| `env` | attrs | `{}` | `$NAME` refs stay literal for pi/antigravity; rewritten per tool |
| `headers` | attrs | `{}` | same `$NAME` rule |
| `cwd` | str | `null` | Autolith: `:directory` (default `:workspace`) |
| `url` | str | `null` | HTTP endpoint; required unless `command` set |
| `oauth` | attrs | `{}` | |
| `timeout` | int | `null` | per-request seconds (Pi default 60); Autolith: `:tool-timeout-seconds` |
| `exposure` | null/`"codemode"`/`"codemode-deferred"`/`"deferred"`/`"direct"`/`"hidden"` | `null` | Pi only |
| `toolExposure` | attrs | `{}` | Pi only, per-tool overrides |
| `description` | str | `null` | Pi only, one sentence |
| `packages` | list of packages | `[]` | stdio servers needing CLI tools: generates a PATH-setting wrapper |
| `approval` | null/`"prompt"`/`"read-only"`/`"allow"`/`"deny"` | `null` | Autolith only; defaults to `:prompt` |

Server names must match `[A-Za-z0-9_-]+`. A name with a space or other
characters is rejected at eval time.

Whole-value env refs (`$NAME`, `${NAME}`, or `{env:NAME}`) become
Autolith `(TARGET :environment "NAME")`. Literal env/header values cannot
appear as strings in `mcp.sexp` (Autolith rejects them); they are rewritten
to `AUTOLITH_MCP_<server>_<KEY>` sources. Use
`lib.autolithProcessEnvironment` to get the process env attrset the Autolith
wrapper must set for those literals.

## Hacking

```
lib/skills.nix           skill eval + SKILL.md emission
lib/mcp.nix              servers -> mcp.json / mcp_config.json / mcp.sexp, per tool
lib/mk-agent-bundle.nix  package builder (tree assembly)
modules/home-manager.nix programs.agent-bundle
tests/unit.nix           pure-eval unit tests
```

Checks: `nix flake check` (unit tests, package-layout smoke test,
autolith-layout, home-manager-eval).
