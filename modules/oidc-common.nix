# Shared interface of the OIDC provider modules. Import an implementation
# (oidc-pocketid.nix or oidc-kanidm.nix), not this file.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.my.oidc;
  hasDomainCertificate = cfg.domain_crt != null && cfg.domain_key != null;

  groupModule =
    { name, ... }:
    {
      options.displayName = lib.mkOption {
        type = lib.types.str;
        default = name;
        description = "Human readable group name.";
      };
    };

  userModule =
    { name, ... }:
    {
      options = {
        displayName = lib.mkOption {
          type = lib.types.str;
          default = name;
          description = "Display name.";
        };

        email = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Primary email address.";
        };

        admin = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Pocket ID: grant admin rights. Kanidm: ignored, administration uses the idm_admin account.";
        };

        groups = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Groups (from services.my.oidc.groups) this user belongs to.";
        };
      };
    };

  clientModule =
    { name, ... }:
    {
      options = {
        name = lib.mkOption {
          type = lib.types.str;
          default = name;
          description = "Display name of the client.";
        };

        callbackURLs = lib.mkOption {
          type = lib.types.nonEmptyListOf lib.types.str;
          description = "Allowed redirect URLs.";
        };

        launchURL = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "URL the provider's app listing links to.";
        };

        secretFile = lib.mkOption {
          type = lib.types.str;
          default = "/secrets/oidc/${name}";
          description = "File holding the client secret. Generated if missing; the provider is updated to match it.";
        };

        secretGroup = lib.mkOption {
          type = lib.types.str;
          default = "root";
          description = "Group that may read secretFile, usually the group of the service using the client.";
        };

        pkce = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether the client must use PKCE.";
        };

        skipConsent = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Pocket ID: skip the consent screen. Kanidm: ignored.";
        };

        allowedGroups = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Groups whose members may use this client. Empty allows every user.";
        };

        services = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "headscale" ];
          description = "Local systemd services using this client. They start after the client is provisioned.";
        };
      };
    };

  secretModule = {
    options = {
      group = lib.mkOption {
        type = lib.types.str;
        default = "root";
      };
      readers = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Additional users granted read access through an ACL.";
      };
    };
  };

  generateSecrets = pkgs.writeShellScript "oidc-secrets" (
    "set -euo pipefail\n"
    + lib.concatStrings (
      lib.mapAttrsToList (path: s: ''
        f=${lib.escapeShellArg path}
        if [ ! -s "$f" ]; then
          mkdir -p "$(dirname "$f")"
          (umask 077 && ${pkgs.openssl}/bin/openssl rand -hex 32 | tr -d '\n' > "$f")
          echo "generated $f"
        fi
        chown root:${lib.escapeShellArg s.group} "$f"
        chmod 0640 "$f"
        ${lib.concatMapStrings (
          u: "${pkgs.acl}/bin/setfacl -m u:${lib.escapeShellArg u}:r \"$f\"\n"
        ) s.readers}
      '') cfg.secrets
    )
  );
in
{
  imports = [
    ./caddy.nix
    ./secrets.nix
  ];

  options.services.my.oidc = {
    implementation = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.enum [
          "pocketid"
          "kanidm"
        ]
      );
      default = null;
      internal = true;
      description = "Set by the imported implementation. Importing two implementations is a conflict.";
    };

    server = lib.mkOption {
      type = lib.types.str;
      default = "";
      example = "id.example.org";
      description = "Public OIDC server name. Empty disables the service.";
    };

    domain_crt = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/secrets/certs/id.example.org/server.crt";
      description = "Path to a pre-existing TLS certificate. Must be set together with domain_key.";
    };

    domain_key = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/secrets/certs/id.example.org/server.key";
      description = "Path to a pre-existing TLS private key. Must be set together with domain_crt.";
    };

    groups = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule groupModule);
      default = { };
      description = "Declaratively managed groups.";
    };

    users = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule userModule);
      default = { };
      description = "Declaratively managed users. Credentials (passkeys) are still enrolled interactively.";
    };

    clients = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule clientModule);
      default = { };
      description = "Declaratively managed OIDC clients, keyed by client ID.";
    };

    issuers = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      readOnly = true;
      description = "Issuer URL per client ID, defined by the implementation.";
    };

    provisionUnit = lib.mkOption {
      type = lib.types.str;
      internal = true;
      description = "Unit that pushes the client secrets to the provider. Set by the implementation.";
    };

    secrets = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule secretModule);
      default = { };
      internal = true;
      description = "Secret files generated by oidc-secrets.service when missing.";
    };

    url = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "https://${cfg.server}";
      description = "Derived public OIDC URL.";
    };
  };

  config = lib.mkIf (cfg.server != "") {
    assertions = [
      {
        assertion = cfg.implementation != null;
        message = "services.my.oidc needs an implementation: import oidc-pocketid.nix or oidc-kanidm.nix.";
      }
      {
        assertion = (cfg.domain_crt == null) == (cfg.domain_key == null);
        message = "services.my.oidc.domain_crt and services.my.oidc.domain_key must be set together.";
      }
    ]
    ++ lib.mapAttrsToList (user: u: {
      assertion = lib.all (g: cfg.groups ? ${g}) u.groups;
      message = "services.my.oidc.users.${user}.groups references undeclared groups.";
    }) cfg.users
    ++ lib.mapAttrsToList (client: c: {
      assertion = lib.all (g: cfg.groups ? ${g}) c.allowedGroups;
      message = "services.my.oidc.clients.${client}.allowedGroups references undeclared groups.";
    }) cfg.clients;

    services.my.oidc.secrets = lib.mapAttrs' (
      _: c: lib.nameValuePair c.secretFile { group = c.secretGroup; }
    ) cfg.clients;

    services.my.secrets.rotate = lib.mapAttrs' (
      _: c:
      lib.nameValuePair c.secretFile {
        generator = "oidc-secrets.service";
        restart = [ cfg.provisionUnit ] ++ map (s: "${s}.service") c.services;
      }
    ) cfg.clients;

    systemd.services = {
      oidc-secrets = {
        description = "Generate missing OIDC secrets";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = generateSecrets;
        };
      };
    }
    // lib.genAttrs (lib.concatMap (c: c.services) (lib.attrValues cfg.clients)) (_: {
      wants = [ "oidc-secrets.service" ];
      after = [ "oidc-secrets.service" ];
    });

    systemd.tmpfiles.rules = lib.optionals hasDomainCertificate [
      "z ${cfg.domain_crt} 0644 root ${config.services.caddy.group} - -"
      "z ${cfg.domain_key} 0640 root ${config.services.caddy.group} - -"
    ];
  };
}
