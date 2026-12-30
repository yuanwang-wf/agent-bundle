# Autolith MCP env/header binding helpers.
#
# Autolith only accepts (TARGET :environment SOURCE) — never string literals
# in :environment / :headers. Literal Nix values are mapped to unique process
# env vars AUTOLITH_MCP_<server>_<KEY> that the Autolith wrapper must set.
{ lib }:
let
  sanitizeEnvIdent = s: builtins.replaceStrings [ "-" ] [ "_" ] (toString s);

  isEnvRef =
    value:
    let
      s = toString value;
    in
    builtins.match "\\$\\{?([A-Za-z_][A-Za-z0-9_]*)\\}?" s != null
    || builtins.match "\\{env:([A-Za-z_][A-Za-z0-9_]*)\\}" s != null;

  envSourceName =
    serverName: key: value:
    let
      s = toString value;
      mDollar = builtins.match "\\$\\{?([A-Za-z_][A-Za-z0-9_]*)\\}?" s;
      mHm = builtins.match "\\{env:([A-Za-z_][A-Za-z0-9_]*)\\}" s;
    in
    if mDollar != null then
      builtins.head mDollar
    else if mHm != null then
      builtins.head mHm
    else
      "AUTOLITH_MCP_${sanitizeEnvIdent serverName}_${sanitizeEnvIdent key}";

  # Attrset of process env vars Autolith must expose for literal MCP bindings.
  processEnvironment =
    servers:
    lib.concatMapAttrs (
      serverName: server:
      let
        active = (server.enable or true) && (server.enabled or true);
        attrs = (server.env or { }) // (server.headers or { });
      in
      if !active then
        { }
      else
        lib.concatMapAttrs (
          key: value:
          if isEnvRef value then
            { }
          else
            {
              ${envSourceName serverName key value} = toString value;
            }
        ) attrs
    ) servers;
in
{
  inherit
    sanitizeEnvIdent
    isEnvRef
    envSourceName
    processEnvironment
    ;
}
