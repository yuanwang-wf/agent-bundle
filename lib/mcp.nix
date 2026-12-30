# MCP server list -> mcp.json / mcp_config.json / mcp.sexp derivation, per
# target (pi | cursor | antigravity | autolith).
#
# `target = "pi"` writes Pi's shape: exposure keys and Pi's `$NAME` env
# interpolation, plus `{ enabled = false; }` entries for servers kept but
# disconnected.
# `target = "cursor"` writes Cursor's shape: same servers minus Pi's exposure
# keys, with `$NAME` rewritten to Cursor's `${env:NAME}`.
# `target = "antigravity"` writes Antigravity's `mcp_config.json` shape: same
# enabled servers minus Pi-only/unsupported keys, keeping values literal (no
# `${env:NAME}` rewrite — Antigravity does not expand JSON env templates).
# `target = "autolith"` writes Autolith's `mcp.sexp` (S-expression), with
# whole-value `$NAME` / `${NAME}` rewritten to `("KEY" :environment "NAME")`.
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
    "autolith"
  ];
  checkedTarget =
    assert lib.assertMsg (lib.elem target validTargets)
      "agent-bundle: unknown MCP target '${target}' (expected one of: ${lib.concatStringsSep ", " validTargets})";
    target;

  forPi = checkedTarget == "pi";
  forCursor = checkedTarget == "cursor";
  forAntigravity = checkedTarget == "antigravity";
  forAutolith = checkedTarget == "autolith";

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

  # --- JSON entry (pi / cursor / antigravity) ----------------------------------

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

  # --- Autolith sexp -----------------------------------------------------------

  escapeLisp =
    s:
    lib.concatStrings (
      map (
        c:
        if c == "\\" then
          "\\\\"
        else if c == "\"" then
          "\\\""
        else
          c
      ) (lib.stringToCharacters (toString s))
    );

  lispString = s: "\"${escapeLisp s}\"";

  # Whole-value `$NAME` / `${NAME}` → Autolith `:environment "NAME"`.
  # Mixed literals keep their string form (Autolith has no partial expansion).
  envRef =
    value:
    let
      s = toString value;
      m = builtins.match "\\$\\{?([A-Za-z_][A-Za-z0-9_]*)\\}?" s;
    in
    if m != null then
      ":environment ${lispString (builtins.head m)}"
    else
      lispString s;

  lispList = items: "(${lib.concatStringsSep " " items})";

  alistEntry = name: value: "(${lispString name} ${envRef value})";

  alist =
    attrs: if attrs == { } then "()" else lispList (lib.mapAttrsToList alistEntry attrs);

  commandFor =
    name: server:
    let
      wrapper = pkgs.writeShellScriptBin "agent-bundle-mcp-${name}" ''
        export PATH="${lib.makeBinPath server.packages}:$PATH"
        exec ${toCommand server.command} "$@"
      '';
    in
    if server.command == null then
      null
    else if server.packages != [ ] then
      toCommand wrapper
    else
      toCommand server.command;

  transportFields =
    name: server:
    let
      cmd = commandFor name server;
      dir = if server.cwd == null then ":workspace" else lispString server.cwd;
    in
    if server.url != null then
      lib.concatStringsSep "\n   " (
        [
          ":type :http"
          ":url ${lispString server.url}"
        ]
        ++ lib.optional (server.headers != { }) ":headers\n   ${alist server.headers}"
      )
    else
      lib.concatStringsSep "\n   " (
        [
          ":type :stdio"
          ":command ${lispString cmd}"
        ]
        ++ lib.optional (server.args != [ ]) (
          ":arguments ${lispList (map (a: lispString (toCommand a)) server.args)}"
        )
        ++ [ ":directory ${dir}" ]
        ++ lib.optional (server.env != { }) ":environment\n   ${alist server.env}"
      );

  approvalKeyword =
    server:
    let
      a = server.approval or null;
    in
    if a == null then
      ":prompt"
    else if lib.isString a then
      ":${lib.removePrefix ":" a}"
    else
      ":prompt";

  serverForm =
    name: server:
    let
      fields = [
        ":name ${lispString name}"
        ":transport\n  (${transportFields name server})"
        ":approval ${approvalKeyword server}"
      ]
      ++ lib.optional (server.timeout != null) ":tool-timeout-seconds ${toString server.timeout}";
    in
    "(${lib.concatStringsSep "\n  " fields})";

  # Autolith wants `:servers ((…) (…))` — a list of server plists. Emitting
  # bare adjacent plists after `:servers` makes later forms look like keys
  # without values ("An MCP native object has a property without a value").
  sexpText =
    let
      forms = map (n: serverForm n enabled.${n}) (lib.attrNames enabled);
      body =
        if forms == [ ] then
          " ()"
        else
          "\n (${lib.concatStringsSep "\n  " forms})";
    in
    ''
      (:version 1
       :servers${body})
    '';

  fileName = if forAntigravity then "antigravity-mcp_config.json" else "${checkedTarget}-mcp.json";
in
if enabled == { } then
  null
else if forAutolith then
  pkgs.writeText "autolith-mcp.sexp" sexpText
else
  pkgs.writeText fileName (builtins.toJSON { mcpServers = lib.mapAttrs entry enabled; })
