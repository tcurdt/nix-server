{
  config,
  lib,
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
in
{
  imports = [
    ./caddy.nix
    ./headscale.nix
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

    # sudo sh -c 'openssl rand -hex 16 | tr -d "\n" > /secrets/headplane-cookie-secret'
    cookieSecretPath = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/headplane-cookie-secret";
      description = "File containing the 32 character Headplane cookie secret.";
    };

    # sudo sh -c 'headscale apikeys create --expiration 999d | tr -d "\n" > /secrets/headplane-api-key'
    apiKeyPath = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/headplane-api-key";
      description = "File containing a Headscale API key. Only used when OIDC is enabled.";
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

      # sudo sh -c 'openssl rand -hex 32 | tr -d "\n" > /secrets/headplane-oidc-client-secret'
      clientSecretPath = lib.mkOption {
        type = lib.types.str;
        default = "/secrets/headplane-oidc-client-secret";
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
    ];

    # headplane runs as the headscale user
    systemd.tmpfiles.rules = [
      "z ${cfg.cookieSecretPath} 0640 root ${config.services.headscale.group} - -"
    ]
    ++ lib.optionals (oidcIssuer != "") [
      "z ${cfg.apiKeyPath} 0640 root ${config.services.headscale.group} - -"
      "z ${cfg.oidc.clientSecretPath} 0640 root ${config.services.headscale.group} - -"
    ];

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
      virtualHosts.${cfg.server}.extraConfig = ''
        reverse_proxy /admin* ${cfg.address}:${toString cfg.port}
      ''
      + lib.optionalString (cfg.server != headscale.server) ''
        redir / /admin 302
      '';
    };

  };
}
