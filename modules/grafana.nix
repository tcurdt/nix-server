{
  config,
  lib,
  ...
}:

let
  cfg = config.services.my.grafana;
  hasDomainCertificate = cfg.domain_crt != null && cfg.domain_key != null;
  listen = "${cfg.address}:${toString cfg.port}";
  oidcIssuer =
    if cfg.oidc.issuer == "" then
      ""
    else if lib.hasPrefix "http://" cfg.oidc.issuer || lib.hasPrefix "https://" cfg.oidc.issuer then
      cfg.oidc.issuer
    else
      "https://${cfg.oidc.issuer}";
  oidcOrigin = lib.head (builtins.match "([a-z]+://[^/]+).*" oidcIssuer);

  # generic_oauth has no discovery
  oidcEndpoints =
    {
      pocketid = {
        name = "Pocket ID";
        auth_url = "${oidcIssuer}/authorize";
        token_url = "${oidcIssuer}/api/oidc/token";
        api_url = "${oidcIssuer}/api/oidc/userinfo";
      };
      kanidm = {
        name = "Kanidm";
        auth_url = "${oidcOrigin}/ui/oauth2";
        token_url = "${oidcOrigin}/oauth2/token";
        api_url = "${oidcIssuer}/userinfo";
      };
    }
    .${cfg.oidc.provider};
in
{
  imports = [
    ./caddy.nix
  ];

  options.services.my.grafana = {
    enable = lib.mkEnableOption "grafana";

    server = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "grafana.example.org";
      description = "Public server name for Grafana. Null disables Caddy registration.";
    };

    address = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Address Grafana listens on.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 3001;
      description = "Port Grafana listens on.";
    };

    domain_crt = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/secrets/certs/grafana.example.org/server.crt";
      description = "Path to a pre-existing TLS certificate. Must be set together with domain_key.";
    };

    domain_key = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/secrets/certs/grafana.example.org/server.key";
      description = "Path to a pre-existing TLS private key. Must be set together with domain_crt.";
    };

    # sudo sh -c 'openssl rand -hex 32 | tr -d "\n" > /secrets/grafana/secret.key'
    secretKeyPath = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/grafana/secret.key";
      description = "File containing Grafana's secret_key.";
    };

    oidc = {
      issuer = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "id.example.org";
        description = "OIDC issuer URL or hostname. Empty disables OIDC login.";
      };

      provider = lib.mkOption {
        type = lib.types.enum [
          "pocketid"
          "kanidm"
        ];
        default = "pocketid";
        description = "OIDC provider behind the issuer; picks the endpoints since Grafana has no discovery.";
      };

      clientId = lib.mkOption {
        type = lib.types.str;
        default = "grafana";
        description = "OIDC client ID used by Grafana.";
      };

      # sudo sh -c 'openssl rand -hex 32 | tr -d "\n" > /secrets/grafana/oidc-client-secret'
      clientSecretPath = lib.mkOption {
        type = lib.types.str;
        default = "/secrets/grafana/oidc-client-secret";
        description = "File containing the Grafana OIDC client secret.";
      };

      scopes = lib.mkOption {
        type = lib.types.str;
        default = "openid profile email";
        description = "OIDC scopes requested by Grafana.";
      };

      allowSignUp = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether Grafana may create users from OIDC logins.";
      };

      adminGroup = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[A-Za-z0-9_.@-]+");
        default = null;
        example = "grafana_admins";
        description = ''
          Value in the groups claim whose members receive Grafana administrator privileges.
          Kanidm puts SPNs there, e.g. grafana_admins@id.example.org.
        '';
      };

      settings = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
        description = "Extra auth.generic_oauth settings merged over the OIDC defaults.";
      };
    };

    settings = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Extra Grafana settings merged over the module defaults.";
    };

    provision = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Grafana provisioning settings.";
    };

    url = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      readOnly = true;
      default = if cfg.server == null then null else "https://${cfg.server}/";
      description = "Derived public Grafana root URL.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = (cfg.domain_crt == null) == (cfg.domain_key == null);
        message = "services.my.grafana.domain_crt and services.my.grafana.domain_key must be set together.";
      }
    ];

    systemd.tmpfiles.rules = [
      "z ${cfg.secretKeyPath} 0640 root grafana - -"
    ]
    ++ lib.optional (oidcIssuer != "") "z ${cfg.oidc.clientSecretPath} 0640 root grafana - -"
    ++ lib.optionals hasDomainCertificate [
      "z ${cfg.domain_crt} 0644 root ${config.services.caddy.group} - -"
      "z ${cfg.domain_key} 0640 root ${config.services.caddy.group} - -"
    ];

    services.grafana = {
      enable = true;
      settings =
        lib.recursiveUpdate
          {
            analytics.reporting_enabled = false;
            auth = lib.optionalAttrs (oidcIssuer != "") {
              disable_login_form = true;
            };
            "auth.basic".enabled = oidcIssuer == "";
            server = {
              http_addr = cfg.address;
              http_port = cfg.port;
            }
            // lib.optionalAttrs (cfg.server != null) {
              domain = cfg.server;
              root_url = cfg.url;
            };
            security = {
              admin_user = "admin";
              admin_email = "admin@localhost";
              admin_password = "admin";
              secret_key = "$__file{${cfg.secretKeyPath}}";
            };
          }
          (
            lib.recursiveUpdate (lib.optionalAttrs (oidcIssuer != "") {
              "auth.generic_oauth" = {
                enabled = true;
                inherit (oidcEndpoints)
                  name
                  auth_url
                  token_url
                  api_url
                  ;
                allow_sign_up = cfg.oidc.allowSignUp;
                client_id = cfg.oidc.clientId;
                client_secret = "$__file{${cfg.oidc.clientSecretPath}}";
                scopes = cfg.oidc.scopes + lib.optionalString (cfg.oidc.adminGroup != null) " groups";
                use_pkce = true;
              }
              // lib.optionalAttrs (cfg.oidc.adminGroup != null) {
                allow_assign_grafana_admin = true;
                role_attribute_path = "contains(groups[*], '${cfg.oidc.adminGroup}') && 'GrafanaAdmin' || 'Viewer'";
                role_attribute_strict = true;
              }
              // cfg.oidc.settings;
            }) cfg.settings
          );
      provision = cfg.provision;
    };

    services.my.caddy = lib.mkIf (cfg.server != null) {
      enable = true;
      virtualHosts.${cfg.server}.extraConfig = ''
        reverse_proxy ${listen}
      ''
      + lib.optionalString hasDomainCertificate ''
        tls ${cfg.domain_crt} ${cfg.domain_key}
      '';
    };
  };
}
