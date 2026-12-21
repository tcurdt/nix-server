{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.my.headplane;
  headscale = config.services.my.headscale;
  oidcIssuer =
    if cfg.oidc.issuer == "" then
      ""
    else if lib.hasPrefix "http://" cfg.oidc.issuer || lib.hasPrefix "https://" cfg.oidc.issuer then
      cfg.oidc.issuer
    else
      "https://${cfg.oidc.issuer}";

  # headplane runs as the headscale user
  ensureSecret = path: command: ''
    f=${lib.escapeShellArg path}
    if [ ! -s "$f" ]; then
      mkdir -p "$(dirname "$f")"
      secret=$(${command})
      (umask 077 && printf '%s' "$secret" > "$f")
      echo "generated $f"
    fi
    chown root:${config.services.headscale.group} "$f"
    chmod 0640 "$f"
  '';
in
{
  imports = [
    ./caddy.nix
    ./headscale.nix
    ./secrets.nix
  ];

  options.services.my.headplane = {
    server = lib.mkOption {
      type = lib.types.str;
      default = "";
      example = "head.example.org";
      description = ''
        Public Headplane server name. Empty disables the service.
        May be the Headscale server name; the UI is served under /admin either way.
      '';
    };

    address = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Address Headplane listens on.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 3002;
      description = "Port Headplane listens on.";
    };

    cookieSecretPath = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/headplane/cookie-secret";
      description = "File containing the 32 character Headplane cookie secret. Generated if missing.";
    };

    apiKeyPath = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/headplane/api-key";
      description = "File containing a Headscale API key. Only used when OIDC is enabled. Generated if missing.";
    };

    apiKeyExpiration = lib.mkOption {
      type = lib.types.str;
      default = "90d";
      description = "Lifetime of the generated Headscale API key. Must be well above services.my.secrets.rotateAt.";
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
        default = "headplane";
        description = "OIDC client ID used by Headplane.";
      };

      # sudo sh -c 'openssl rand -hex 32 | tr -d "\n" > /secrets/headplane/oidc-client-secret'
      clientSecretPath = lib.mkOption {
        type = lib.types.str;
        default = "/secrets/headplane/oidc-client-secret";
        description = "File containing the Headplane OIDC client secret.";
      };

      pkce = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether to use PKCE.";
      };

      disableApiKeyLogin = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether to only allow OIDC login.";
      };
    };

    certificateDir = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/secrets/letsencrypt/headplane.tail.example.org";
      description = "Directory with cert.pem and key.pem for Caddy. Null lets Caddy obtain a certificate itself.";
    };

    tailnetOnly = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Drop requests not coming from Tailscale addresses. Needs a server name of its own.";
    };

    extraSettings = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Extra Headplane settings merged over the module defaults.";
    };

    url = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "https://${cfg.server}";
      description = "Derived public Headplane URL.";
    };
  };

  config = lib.mkIf (cfg.server != "") {
    assertions = [
      {
        assertion = headscale.server != "";
        message = "services.my.headscale.server must be set when services.my.headplane.server is set.";
      }
      {
        assertion = !(cfg.tailnetOnly || cfg.certificateDir != null) || cfg.server != headscale.server;
        message = "services.my.headplane.tailnetOnly and certificateDir need a server name other than Headscale's.";
      }
    ];

    systemd.tmpfiles.rules = lib.optionals (oidcIssuer != "") [
      "z ${cfg.oidc.clientSecretPath} 0640 root ${config.services.headscale.group} - -"
    ];

    systemd.services.headplane-secrets = {
      description = "Generate missing Headplane secrets";
      requiredBy = [ "headplane.service" ];
      before = [ "headplane.service" ];
      after = [ "headscale.service" ];
      path = [
        pkgs.openssl
        config.services.headscale.package
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script =
        # 16 bytes hex encoded, headplane wants exactly 32 characters
        ensureSecret cfg.cookieSecretPath "openssl rand -hex 16"
        + lib.optionalString (oidcIssuer != "") (
          ''
            # headscale is Type=simple, wait for the socket its cli talks to
            for _ in $(seq 30); do [ -S /run/headscale/headscale.sock ] && break; sleep 1; done
          ''
          + ensureSecret cfg.apiKeyPath "headscale apikeys create --expiration ${cfg.apiKeyExpiration}"
        );
    };

    services.my.secrets.rotate = {
      ${cfg.cookieSecretPath} = {
        generator = "headplane-secrets.service";
        restart = [ "headplane.service" ];
      };
    }
    // lib.optionalAttrs (oidcIssuer != "") {
      ${cfg.apiKeyPath} = {
        generator = "headplane-secrets.service";
        restart = [ "headplane.service" ];
        # the replaced key would stay valid until it expires
        postRotate = ''
          key=$(cat "$old")
          case $key in
            hskey-api-*) prefix=''${key:10:12} ;;
            *) prefix=''${key%%.*} ;;
          esac
          ${config.services.headscale.package}/bin/headscale apikeys delete --prefix "$prefix"
        '';
      };
    };

    services.headplane = {
      enable = true;

      settings = lib.mkMerge [
        {
          server = {
            host = cfg.address;
            port = cfg.port;
            base_url = cfg.url;
            cookie_secret_path = cfg.cookieSecretPath;
          };
          headscale = {
            url = "http://${config.services.headscale.address}:${toString config.services.headscale.port}";
            public_url = headscale.url;
            # string, not derivation: upstream filterAttrsRecursive would walk into it and trip the stdenv.is* deprecation warnings
            config_path = "${config.services.headscale.configFile}";
          };
        }
        (lib.mkIf (oidcIssuer != "") {
          headscale.api_key_path = cfg.apiKeyPath;
          oidc = {
            # "enabled", the upstream warning wrongly says "enable"
            enabled = true;
            issuer = oidcIssuer;
            client_id = cfg.oidc.clientId;
            client_secret_path = cfg.oidc.clientSecretPath;
            use_pkce = cfg.oidc.pkce;
            disable_api_key_login = cfg.oidc.disableApiKeyLogin;
          };
        })
        cfg.extraSettings
      ];
    };

    services.my.caddy = {
      enable = true;
      virtualHosts.${cfg.server}.extraConfig =
        lib.optionalString (cfg.certificateDir != null) ''
          tls ${cfg.certificateDir}/cert.pem ${cfg.certificateDir}/key.pem
        ''
        + (
          let
            # an exact / match, headscale serves nothing there
            routes = ''
              reverse_proxy /admin* ${cfg.address}:${toString cfg.port}
              redir / /admin 302
            '';
          in
          if cfg.tailnetOnly then
            ''
              @outside not remote_ip 100.64.0.0/10 fd7a:115c:a1e0::/48
              handle @outside {
                abort
              }
              handle {
                ${routes}
              }
            ''
          else
            routes
        );
    };

  };
}
