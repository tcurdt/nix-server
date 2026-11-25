{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.my.headscale;

  domainSuffix = ".${cfg.domain}";
  isUnder = n: lib.hasSuffix domainSuffix n && n != domainSuffix;
  # app.tail.example.org -> app
  nodeName = n: lib.removeSuffix domainSuffix n;
  aliasNodes = lib.mapAttrs (_: nodeName) cfg.aliases;

  syncAliases = pkgs.writeShellApplication {
    name = "headscale-sync-aliases";
    runtimeInputs = [
      config.services.headscale.package
      pkgs.jq
      pkgs.coreutils
    ];
    text = ''
      out=${lib.escapeShellArg cfg.extraRecordsPath}
      aliases=${lib.escapeShellArg (builtins.toJSON aliasNodes)}

      # headscale is Type=simple, wait for the socket its cli talks to
      for _ in $(seq 30); do [ -S /run/headscale/headscale.sock ] && break; sleep 1; done

      nodes=$(headscale nodes list -o json)

      jq -r --argjson aliases "$aliases" '
        (. // []) as $nodes
        | $aliases | to_entries[]
        | select(.value as $n | $nodes | any(.given_name == $n) | not)
        | "warning: \(.key): no node named \(.value)"
      ' <<<"$nodes" >&2

      records=$(jq -S --argjson aliases "$aliases" '
        (. // []) as $nodes
        | [ $aliases | to_entries[]
            | .key as $name
            | .value as $n
            | ($nodes | map(select(.given_name == $n)) | first) // empty
            | .ip_addresses // [] | .[]
            | { name: $name, type: (if test(":") then "AAAA" else "A" end), value: . } ]
        | sort_by(.name, .type, .value)
      ' <<<"$nodes")

      if [ "$records" != "$(cat "$out" 2>/dev/null)" ]; then
        tmp=$(mktemp "$out.XXXXXX")
        printf '%s\n' "$records" > "$tmp"
        chmod 0640 "$tmp"
        # headscale watches the file and picks up the change
        mv "$tmp" "$out"
        echo "updated $out"
        printf '%s\n' "$records"
      fi
    '';
  };
  oidcIssuer =
    if cfg.oidc.issuer == "" then
      ""
    else if lib.hasPrefix "http://" cfg.oidc.issuer || lib.hasPrefix "https://" cfg.oidc.issuer then
      cfg.oidc.issuer
    else
      "https://${cfg.oidc.issuer}";
in
{
  imports = [
    ./caddy.nix
  ];

  options.services.my.headscale = {
    server = lib.mkOption {
      type = lib.types.str;
      default = "";
      example = "head.example.org";
      description = "Public Headscale server name. Empty disables the service.";
    };

    domain = lib.mkOption {
      type = lib.types.str;
      default = "";
      example = "tail.example.org";
      description = "MagicDNS base domain.";
    };

    nameservers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "1.1.1.1" ];
      description = "Global DNS nameservers passed to Tailscale clients. Empty disables overriding local DNS.";
    };

    address = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Address Headscale listens on.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = "Port Headscale listens on.";
    };

    oidc = {
      issuer = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "id.example.org";
        description = "OIDC issuer URL or hostname. Empty disables OIDC login.";
      };

      clientId = lib.mkOption {
        type = lib.types.str;
        default = "headscale";
        description = "OIDC client ID used by Headscale.";
      };

      # sudo sh -c 'openssl rand -hex 32 | tr -d "\n" > /secrets/headscale/oidc-client-secret'
      clientSecretPath = lib.mkOption {
        type = lib.types.str;
        default = "/secrets/headscale/oidc-client-secret";
        description = "File containing the Headscale OIDC client secret.";
      };

      pkce = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether to use PKCE.";
      };

      allowedUsers = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "OIDC users allowed to log in. Empty leaves Headscale's default behavior.";
      };
    };

    aliases = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        "grafana.tail.example.org" = "monitor.tail.example.org";
      };
      description = ''
        Extra MagicDNS names resolving to the addresses of a node. Both sides
        are full names under `domain`. The records are looked up from the
        node list periodically, so they follow the node's addresses.
      '';
    };

    extraRecordsPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/headscale/extra-records.json";
      description = "Generated file headscale reads the alias records from.";
    };

    extraSettings = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Extra Headscale settings merged over the module defaults.";
    };

    url = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "https://${cfg.server}";
      description = "Derived public Headscale URL.";
    };
  };

  config = lib.mkIf (cfg.server != "") {
    assertions = [
      {
        assertion = cfg.domain != "";
        message = "services.my.headscale.dns must be set when services.my.headscale.server is set.";
      }
    ]
    ++ lib.mapAttrsToList (name: target: {
      assertion = isUnder name && isUnder target && !(lib.hasInfix "." (nodeName target));
      message = "services.my.headscale.aliases: ${name} = ${target} must both be under ${cfg.domain}, the target a node name.";
    }) cfg.aliases;

    services.headscale = {
      enable = true;
      address = cfg.address;
      port = cfg.port;

      settings = {
        server_url = cfg.url;
        dns = {
          base_domain = cfg.domain;
          magic_dns = true;
          override_local_dns = cfg.nameservers != [ ];
          nameservers.global = cfg.nameservers;
        }
        // lib.optionalAttrs (cfg.aliases != { }) {
          extra_records_path = cfg.extraRecordsPath;
        };
        log.level = "info";
      }
      // lib.optionalAttrs (oidcIssuer != "") {
        oidc = {
          issuer = oidcIssuer;
          client_id = cfg.oidc.clientId;
          client_secret_path = cfg.oidc.clientSecretPath;
          pkce.enabled = cfg.oidc.pkce;
        }
        // lib.optionalAttrs (cfg.oidc.allowedUsers != [ ]) {
          allowed_users = cfg.oidc.allowedUsers;
        };
      }
      // cfg.extraSettings;
    };

    # headscale refuses to start when the records file is missing
    systemd.services.headscale.serviceConfig.ExecStartPre = lib.mkIf (cfg.aliases != { }) [
      (pkgs.writeShellScript "headscale-seed-extra-records" ''
        f=${lib.escapeShellArg cfg.extraRecordsPath}
        [ -s "$f" ] || printf '[]\n' > "$f"
      '')
    ];

    systemd.services.headscale-sync-aliases = lib.mkIf (cfg.aliases != { }) {
      description = "Resolve Headscale DNS aliases to node addresses";
      wantedBy = [ "headscale.service" ];
      after = [ "headscale.service" ];
      requires = [ "headscale.service" ];
      startAt = "*:0/15";
      serviceConfig = {
        Type = "oneshot";
        User = config.services.headscale.user;
        Group = config.services.headscale.group;
        ExecStart = lib.getExe syncAliases;
      };
    };

    # the timer unit above is inactive between runs, so a switch doesn't rerun
    # it. this one stays active and its script embeds the aliases, so a changed
    # alias gets applied on switch instead of at the next timer run.
    systemd.services.headscale-apply-aliases = lib.mkIf (cfg.aliases != { }) {
      description = "Resolve Headscale DNS aliases after a change";
      wantedBy = [ "multi-user.target" ];
      after = [ "headscale.service" ];
      requires = [ "headscale.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = config.services.headscale.user;
        Group = config.services.headscale.group;
        ExecStart = lib.getExe syncAliases;
      };
    };

    services.my.caddy = {
      enable = true;
      virtualHosts.${cfg.server}.extraConfig = ''
        reverse_proxy ${config.services.headscale.address}:${toString config.services.headscale.port}
      '';
    };

  };
}
