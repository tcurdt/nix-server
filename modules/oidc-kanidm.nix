{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.my.oidc;

  # kanidm refuses to serve plain http, so it gets a self-signed cert that only caddy talks to
  tlsDir = "/var/lib/kanidm-tls";

  originOf = url: lib.head (builtins.match "([a-z]+://[^/]+).*" url);
in
{
  imports = [
    ./caddy.nix
    ./oidc-common.nix
  ];

  options.services.my.oidc = {
    address = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Address Kanidm listens on.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8443;
      description = "Port Kanidm listens on.";
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.kanidmWithSecretProvisioning_1_12;
      description = "Kanidm package. Needs the secret provisioning patches.";
    };

    domain = lib.mkOption {
      type = lib.types.str;
      default = cfg.server;
      description = "Kanidm domain. Changing it later requires a domain rename.";
    };

    # kanidm login -D idm_admin
    adminPasswordFile = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/kanidm/admin-password";
      description = "File containing the admin password. Generated if missing.";
    };

    idmAdminPasswordFile = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/kanidm/idm-admin-password";
      description = "File containing the idm_admin password. Generated if missing.";
    };

    extraSettings = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Extra Kanidm server settings merged over the module defaults.";
    };
  };

  config = lib.mkMerge [
    {
      services.my.oidc.issuers = lib.mapAttrs (id: _: "${cfg.url}/oauth2/openid/${id}") cfg.clients;
    }

    (lib.mkIf (cfg.server != "") {
      services.my.oidc.implementation = "kanidm";
      # provisioning runs in kanidm's ExecStartPost; it also resets the admin passwords to the files
      services.my.oidc.provisionUnit = "kanidm.service";

      services.my.secrets.rotate = lib.genAttrs [ cfg.adminPasswordFile cfg.idmAdminPasswordFile ] (_: {
        generator = "oidc-secrets.service";
        restart = [ "kanidm.service" ];
      });

      # provisioning runs as the kanidm user
      services.my.oidc.secrets = {
        ${cfg.adminPasswordFile}.group = "kanidm";
        ${cfg.idmAdminPasswordFile}.group = "kanidm";
      }
      // lib.mapAttrs' (_: c: lib.nameValuePair c.secretFile { readers = [ "kanidm" ]; }) cfg.clients;

      services.kanidm = {
        package = cfg.package;

        server = {
          enable = true;
          settings = {
            origin = cfg.url;
            domain = cfg.domain;
            bindaddress = "${cfg.address}:${toString cfg.port}";
            tls_chain = "${tlsDir}/chain.pem";
            tls_key = "${tlsDir}/key.pem";
            http_client_address_info.x-forward-for = [
              "127.0.0.1"
              "::1"
            ];
          }
          // cfg.extraSettings;
        };

        # the cli for admin tasks like issuing credential reset tokens
        client = {
          enable = true;
          settings.uri = cfg.url;
        };

        provision = {
          enable = true;
          instanceUrl = "https://localhost:${toString cfg.port}";
          adminPasswordFile = cfg.adminPasswordFile;
          idmAdminPasswordFile = cfg.idmAdminPasswordFile;

          groups = lib.mapAttrs (_: _: { }) cfg.groups;

          persons = lib.mapAttrs (_: u: {
            inherit (u) displayName groups;
            mailAddresses = lib.optional (u.email != null) u.email;
          }) cfg.users;

          systems.oauth2 = lib.mapAttrs (_: c: {
            displayName = c.name;
            originUrl = c.callbackURLs;
            originLanding = if c.launchURL != null then c.launchURL else originOf (lib.head c.callbackURLs);
            basicSecretFile = c.secretFile;
            preferShortUsername = true;
            allowInsecureClientDisablePkce = !c.pkce;
            # kanidm only lets members of scope-mapped groups log in
            scopeMaps =
              lib.genAttrs (if c.allowedGroups == [ ] then [ "idm_all_persons" ] else c.allowedGroups)
                (_: [
                  "openid"
                  "profile"
                  "email"
                  "groups"
                ]);
          }) cfg.clients;
        };
      };

      systemd.services = {
        kanidm-tls = {
          description = "Generate the internal Kanidm TLS certificate";
          requiredBy = [ "kanidm.service" ];
          before = [ "kanidm.service" ];
          path = [ pkgs.openssl ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            mkdir -p ${tlsDir}
            if [ ! -s ${tlsDir}/key.pem ]; then
              openssl req -x509 -nodes -days 36500 \
                -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
                -subj /CN=localhost -addext subjectAltName=DNS:localhost,IP:127.0.0.1 \
                -keyout ${tlsDir}/key.pem -out ${tlsDir}/chain.pem
            fi
            chown kanidm:kanidm ${tlsDir}/key.pem ${tlsDir}/chain.pem
            chmod 0400 ${tlsDir}/key.pem
            chmod 0444 ${tlsDir}/chain.pem
          '';
        };

        kanidm = {
          wants = [ "oidc-secrets.service" ];
          after = [ "oidc-secrets.service" ];
        };

        # caddy reads the trust pool when loading its config; a missing file fails every vhost
        caddy = {
          wants = [ "kanidm-tls.service" ];
          after = [ "kanidm-tls.service" ];
        };
      }
      # provisioning happens in kanidm's ExecStartPost
      // lib.genAttrs (lib.concatMap (c: c.services) (lib.attrValues cfg.clients)) (_: {
        wants = [ "kanidm.service" ];
        after = [ "kanidm.service" ];
      });

      services.my.caddy = {
        enable = true;
        virtualHosts.${cfg.server}.extraConfig = ''
          reverse_proxy https://${cfg.address}:${toString cfg.port} {
            transport http {
              tls_server_name localhost
              tls_trust_pool file ${tlsDir}/chain.pem
            }
          }
        ''
        + lib.optionalString (cfg.domain_crt != null) ''
          tls ${cfg.domain_crt} ${cfg.domain_key}
        '';
      };
    })
  ];
}
