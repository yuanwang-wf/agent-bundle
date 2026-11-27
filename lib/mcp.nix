# MCP server list -> mcp.json / mcp_config.json derivation, per target
# (pi | cursor | antigravity).
#
# `target = "pi"` writes Pi's shape: exposure keys and Pi's `$NAME` env
# interpolation, plus `{ enabled = false; }` entries for servers kept but
# disconnected.
# `target = "cursor"` writes Cursor's shape: same servers minus Pi's exposure
# keys, with `$NAME` rewritten to Cursor's `${env:NAME}`.
# `target = "antigravity"` writes Antigravity's `mcp_config.json` shape: same
# enabled servers minus Pi-only/unsupported keys, keeping values literal (no
# `${env:NAME}` rewrite — Antigravity does not expand JSON env templates).
#
# Stdio servers that need CLI tools get a PATH-setting wrapper: Pi does not
# expand `env.PATH`, so prefixing it there would silently break.
{ lib }:

{
  pkgs,
  servers,
  target ? "pi",
}:
let
  validTargets = [
    "pi"
    "cursor"
    "antigravity"
  ];
  checkedTarget =
    assert lib.assertMsg (lib.elem target validTargets)
      "agent-bundle: unknown MCP target '${target}' (expected one of: ${lib.concatStringsSep ", " validTargets})";
    target;

  forPi = checkedTarget == "pi";
  forCursor = checkedTarget == "cursor";
  forAntigravity = checkedTarget == "antigravity";

  enabled = lib.filterAttrs (_: server: server.enable && (forPi || server.enabled)) servers;

  toCommand = value: if lib.isDerivation value then lib.getExe value else toString value;

  # Pi expands `$NAME` and `${NAME}` against the environment when it launches
  # a server. Cursor reads the same file but substitutes with `${env:NAME}`,
  # so a shared value is rewritten. Antigravity does not expand `${env:NAME}`,
  # so values stay literal there.
  substituteEnv =
    value:
    if !forCursor then
      toString value
    else
      lib.concatStrings (
        map (chunk: if builtins.isList chunk then "\${env:${builtins.head chunk}}" else chunk) (
          builtins.split "\\$\\{?([A-Za-z_][A-Za-z0-9_]*)\\}?" (toString value)
        )
      );

  entry =
    name: server:
    let
      wrapper = pkgs.writeShellScriptBin "agent-bundle-mcp-${name}" ''
        export PATH="${lib.makeBinPath server.packages}:$PATH"
        exec ${toCommand server.command} "$@"
      '';

      commandValue =
        if server.command == null then
          null
        else if server.packages != [ ] then
          toCommand wrapper
        else
          toCommand server.command;

      json = lib.filterAttrs (_: v: v != null && v != [ ] && v != { }) {
        inherit (server)
          type
          url
          oauth
          timeout
          exposure
          toolExposure
          description
          ;
        command = commandValue;
        args = if server.args == [ ] then null else map toCommand server.args;
        env = if server.env == { } then null else lib.mapAttrs (_: v: substituteEnv v) server.env;
        headers =
          if server.headers == { } then null else lib.mapAttrs (_: v: substituteEnv v) server.headers;
        cwd = server.cwd;
      };

      # Cursor knows none of Pi's exposure keys. `type` never travels either:
      # Cursor infers the transport from `command`/`url`, and a value it does
      # not know (e.g. `streamable-http`) makes it discard the whole file.
      cursorDrop = [
        "exposure"
        "toolExposure"
        "description"
        "type"
      ];

      # Antigravity's mcp_config.json accepts stdio (command, args, env, cwd)
      # and Streamable HTTP (url, headers). Strip Pi-only and unsupported keys.
      antigravityDrop = cursorDrop ++ [
        "oauth"
        "timeout"
      ];

      shared =
        if forCursor then
          lib.removeAttrs json cursorDrop
        else if forAntigravity then
          lib.removeAttrs json antigravityDrop
        else
          json;
    in
    if server.enabled then
      if server.url != null then lib.removeAttrs shared [ "command" ] else shared
    else
      { enabled = false; };

  fileName = if forAntigravity then "antigravity-mcp_config.json" else "${checkedTarget}-mcp.json";
in
if enabled == { } then
  null
else
  pkgs.writeText fileName (builtins.toJSON { mcpServers = lib.mapAttrs entry enabled; })
