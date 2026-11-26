{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.my.forgejo;
  hasDomainCertificate = cfg.domain_crt != null && cfg.domain_key != null;
  oidcIssuer =
    if cfg.oidc.issuer == "" then
      ""
    else if lib.hasPrefix "http://" cfg.oidc.issuer || lib.hasPrefix "https://" cfg.oidc.issuer then
      cfg.oidc.issuer
    else
      "https://${cfg.oidc.issuer}";

  tailnetRanges = [
    "100.64.0.0/10"
    "fd7a:115c:a1e0::/48"
  ];

  q = lib.escapeShellArg;
  forgejoExe = lib.getExe config.services.forgejo.package;
  appIni = "${config.services.forgejo.customDir}/conf/app.ini";

  # runs in forgejo's preStart: after the migrations, before the web server
  # loads the auth sources. a restart (e.g. after secret rotation) re-syncs it.
  syncOidcSource = ''
    secret=$(< "$CREDENTIALS_DIRECTORY/oidc-client-secret")
    auth_id=$(${forgejoExe} admin auth list --config ${q appIni} \
      | ${lib.getExe pkgs.gawk} -v name=${q cfg.oidc.name} 'NR > 1 && $2 == name { print $1 }')

    args=(
      --config ${q appIni}
      --name ${q cfg.oidc.name}
      --provider openidConnect
      --key ${q cfg.oidc.clientId}
      --secret "$secret"
      --auto-discover-url ${q "${oidcIssuer}/.well-known/openid-configuration"}
      --skip-local-2fa
      --scopes openid --scopes email --scopes profile --scopes groups
      --group-claim-name groups
      --admin-group ${q (if cfg.oidc.adminGroup == null then "" else cfg.oidc.adminGroup)}
    )

    # both fetch the discovery document, adding is rolled back when that fails
    for try in $(seq 30); do
      if [ -n "$auth_id" ]; then
        ${forgejoExe} admin auth update-oauth --id "$auth_id" "''${args[@]}" && break
      else
        ${forgejoExe} admin auth add-oauth "''${args[@]}" && echo "added auth source ${cfg.oidc.name}" && break
      fi
      if [ "$try" = 30 ]; then
        # don't block forgejo; the next restart syncs again
        echo "warning: could not sync auth source ${cfg.oidc.name}, is ${oidcIssuer} reachable?" >&2
        break
      fi
      sleep 2
    done
  '';

  # forgejo has no user sync for oauth2 sources and no cli for prohibit_login,
  # so the accounts of the source are updated in the database directly.
  # prohibit_login locks out web sessions, api, git over http and ssh.
  sqlString = s: "'${lib.replaceStrings [ "'" ] [ "''" ] s}'";
  sqlList = l: "(${lib.concatMapStringsSep ", " (u: sqlString (lib.toLower u)) l})";
  fromSource = "login_source = (SELECT id FROM login_source WHERE name = ${sqlString cfg.oidc.name})";
  syncColumn = column: wanted: ''
    UPDATE "user" SET ${column} = NOT ${column}
      WHERE ${fromSource} AND ${column} != (${wanted})
      RETURNING 'forgejo user ' || name || ': ${column} = ' || ${column};
  '';
  syncUsers =
    lib.optionalString (cfg.oidc.allowedUsers != null) (
      syncColumn "prohibit_login" "lower_name NOT IN ${sqlList cfg.oidc.allowedUsers}"
    )
    + lib.optionalString (cfg.oidc.adminUsers != null) (
      syncColumn "is_admin" "lower_name IN ${sqlList cfg.oidc.adminUsers}"
    );
in
{
  imports = [
    ./caddy.nix
  ];

  options.services.my.forgejo = {
    server = lib.mkOption {
      type = lib.types.str;
      default = "";
      example = "git.example.org";
      description = "Public Forgejo server name. Empty disables the service.";
    };

    address = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Address Forgejo listens on.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 3000;
      description = "Port Forgejo listens on.";
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.forgejo-lts;
      defaultText = lib.literalExpression "pkgs.forgejo-lts";
      example = lib.literalExpression "pkgs.forgejo";
      description = "Forgejo package. Major upgrades migrate the database, there is no way back.";
    };

    lfs = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to enable Forgejo LFS support.";
    };

    selfRegistration = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether to allow self-service registration with a local account. Ignored when OIDC is enabled.";
    };

    domain_crt = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/secrets/certs/git.example.org/server.crt";
      description = "Path to a pre-existing TLS certificate. Must be set together with domain_key.";
    };

    domain_key = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/secrets/certs/git.example.org/server.key";
      description = "Path to a pre-existing TLS private key. Must be set together with domain_crt.";
    };

    certificateDir = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/var/lib/acme-dns-client/tail.example.org";
      description = "Directory with cert.pem and key.pem for Caddy, managed elsewhere. Alternative to domain_crt/domain_key.";
    };

    tailnetOnly = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Drop web requests and refuse git over SSH not coming from Tailscale addresses.";
    };

    oidc = {
      issuer = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "id.example.org";
        description = "OIDC issuer URL or hostname. Empty disables OIDC login.";
      };

      name = lib.mkOption {
        type = lib.types.str;
        default = "pocket-id";
        description = "Forgejo authentication source name. Shown on the login button and part of the callback URL.";
      };

      clientId = lib.mkOption {
        type = lib.types.str;
        default = "forgejo";
        description = "OIDC client ID used by Forgejo.";
      };

      clientSecretPath = lib.mkOption {
        type = lib.types.str;
        default = "/secrets/forgejo/oidc-client-secret";
        description = "File containing the Forgejo OIDC client secret.";
      };

      adminGroup = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "forgejo_admins";
        description = ''
          Value in the groups claim whose members receive Forgejo administrator privileges,
          synced on every login. Kanidm puts SPNs there, e.g. forgejo_admins@id.example.org.
        '';
      };

      allowedUsers = lib.mkOption {
        type = lib.types.nullOr (lib.types.listOf lib.types.str);
        default = null;
        example = [ "alice" ];
        description = ''
          Usernames of this source's accounts that may use Forgejo. Every other account
          of the source gets prohibit_login on each deploy; listed ones get it cleared.
          Null leaves prohibit_login alone. Needs the sqlite3 database.
        '';
      };

      adminUsers = lib.mkOption {
        type = lib.types.nullOr (lib.types.listOf lib.types.str);
        default = null;
        example = [ "alice" ];
        description = ''
          Usernames of this source's accounts that are Forgejo administrators, applied
          on each deploy. adminGroup only updates the flag when someone logs in.
          Null leaves is_admin alone. Needs the sqlite3 database.
        '';
      };

      callbackURL = lib.mkOption {
        type = lib.types.str;
        readOnly = true;
        default = "${cfg.url}user/oauth2/${cfg.oidc.name}/callback";
        description = "Derived OIDC redirect URL to register with the provider.";
      };
    };

    runners = lib.mkOption {
      default = { };
      example = {
        builder = { };
      };
      description = ''
        Actions runners registered with a shared secret, keyed by runner name.
        The token comes from the runner machine, see modules/forgejo-runner.nix.
      '';
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options = {
              tokenFile = lib.mkOption {
                type = lib.types.str;
                default = "/secrets/forgejo/runners/${name}";
                description = "Copy of the runner's token, readable by the forgejo group. Put there by `just runner`.";
              };

              scope = lib.mkOption {
                type = lib.types.str;
                default = "";
                example = "tcurdt/repo";
                description = "{owner}[/{repo}] the runner is limited to. Empty makes it available to all repositories.";
              };
            };
          }
        )
      );
    };

    extraSettings = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Extra Forgejo settings merged over the module defaults.";
    };

    url = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "https://${cfg.server}/";
      description = "Derived public Forgejo root URL.";
    };
  };

  config = lib.mkIf (cfg.server != "") {
    assertions = [
      {
        assertion = (cfg.domain_crt == null) == (cfg.domain_key == null);
        message = "services.my.forgejo.domain_crt and services.my.forgejo.domain_key must be set together.";
      }
      {
        assertion = !(hasDomainCertificate && cfg.certificateDir != null);
        message = "services.my.forgejo: set either domain_crt/domain_key or certificateDir, not both.";
      }
      {
        assertion = syncUsers == "" || config.services.forgejo.database.type == "sqlite3";
        message = "services.my.forgejo.oidc.allowedUsers and adminUsers need the sqlite3 database.";
      }
    ];

    systemd.tmpfiles.rules = lib.optionals hasDomainCertificate [
      "z ${cfg.domain_crt} 0644 root ${config.services.caddy.group} - -"
      "z ${cfg.domain_key} 0640 root ${config.services.caddy.group} - -"
    ];

    services.forgejo = {
      enable = true;
      package = cfg.package;
      lfs.enable = cfg.lfs;

      settings = lib.recursiveUpdate {
        server = {
          DOMAIN = cfg.server;
          ROOT_URL = cfg.url;
          HTTP_ADDR = cfg.address;
          HTTP_PORT = cfg.port;
        };

        service =
          if oidcIssuer != "" then
            {
              # registration has to stay enabled for the external accounts
              DISABLE_REGISTRATION = false;
              ALLOW_ONLY_EXTERNAL_REGISTRATION = true;
              SHOW_REGISTRATION_BUTTON = false;
              ENABLE_BASIC_AUTHENTICATION = false;
              ENABLE_INTERNAL_SIGNIN = false;
            }
          else
            {
              DISABLE_REGISTRATION = !cfg.selfRegistration;
            };

        oauth2_client = lib.optionalAttrs (oidcIssuer != "") {
          ENABLE_AUTO_REGISTRATION = true;
          # older versions lack "preferred_username"; there the oidc provider
          # fills nickname from preferred_username when there is no nickname claim
          USERNAME = if lib.versionAtLeast cfg.package.version "17" then "preferred_username" else "nickname";
          ACCOUNT_LINKING = "auto";
          REGISTER_EMAIL_CONFIRM = false;
        };

        openid = lib.optionalAttrs (oidcIssuer != "") {
          ENABLE_OPENID_SIGNIN = false;
          ENABLE_OPENID_SIGNUP = false;
        };

        session.COOKIE_SECURE = true;
      } cfg.extraSettings;
    };

    systemd.services.forgejo = lib.mkIf (oidcIssuer != "") {
      # the issuer is usually served by the local caddy
      after = [ "caddy.service" ];
      # read by systemd as root, so the file permissions don't matter to forgejo
      serviceConfig.LoadCredential = [ "oidc-client-secret:${cfg.oidc.clientSecretPath}" ];
      preStart = lib.mkAfter syncOidcSource;
    };

    # idempotent; reruns on switch when the runner list changes and from `just runner`
    systemd.services.forgejo-runners = lib.mkIf (cfg.runners != { }) {
      description = "Register the Forgejo Actions runners";
      wantedBy = [ "multi-user.target" ];
      requires = [ "forgejo.service" ];
      after = [ "forgejo.service" ];
      environment = {
        FORGEJO_WORK_DIR = config.services.forgejo.stateDir;
        FORGEJO_CUSTOM = config.services.forgejo.customDir;
        # forgejo dies without it; systemd only sets it along with User=
        HOME = config.services.forgejo.stateDir;
      };
      # runs as root to read the tokens, /secrets may not be traversable by
      # forgejo; only the cli runs as forgejo
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        WorkingDirectory = config.services.forgejo.stateDir;
      };
      script = lib.concatStrings (
        lib.mapAttrsToList (name: r: ''
          if [ -r ${q r.tokenFile} ]; then
            # --secret-stdin is a string flag upstream; it needs a (ignored) value
            uuid=$(tr -d '[:space:]' < ${q r.tokenFile} \
              | ${pkgs.util-linux}/bin/setpriv \
                --reuid=${q config.services.forgejo.user} --regid=${q config.services.forgejo.group} --init-groups \
                ${forgejoExe} --config ${q appIni} forgejo-cli actions register \
                --name ${q name} --scope ${q r.scope} --keep-labels --secret-stdin=-)
            echo "runner ${name}: $uuid"
          else
            echo "runner ${name}: no token at ${r.tokenFile} yet, run: just runner <machine>"
          fi
        '') cfg.runners
      );
    };

    # separate from forgejo, so a membership change only reruns this unit on
    # switch instead of restarting forgejo. forgejo reads the flags from the
    # database on every request, so they apply immediately.
    systemd.services.forgejo-sync-users = lib.mkIf (oidcIssuer != "" && syncUsers != "") {
      description = "Sync Forgejo account status with the OIDC group members";
      wantedBy = [ "multi-user.target" ];
      # forgejo is Type=notify, so its migrations have run once it is active
      requires = [ "forgejo.service" ];
      after = [ "forgejo.service" ];
      serviceConfig = {
        Type = "oneshot";
        # active after the run, so a changed unit gets restarted on switch
        RemainAfterExit = true;
        User = config.services.forgejo.user;
        Group = config.services.forgejo.group;
      };
      script = ''
        ${lib.getBin pkgs.sqlite}/bin/sqlite3 -cmd '.timeout 10000' ${q config.services.forgejo.database.path} \
          < ${pkgs.writeText "forgejo-sync-users.sql" syncUsers}
      '';
    };

    # git over ssh goes through the system sshd as the forgejo user
    services.openssh.extraConfig = lib.mkIf cfg.tailnetOnly ''
      Match User ${config.services.forgejo.user} Address *,${
        lib.concatMapStringsSep "," (r: "!${r}") tailnetRanges
      }
        AuthorizedKeysFile none
      Match All
    '';

    services.my.caddy = {
      enable = true;
      virtualHosts.${cfg.server}.extraConfig =
        lib.optionalString hasDomainCertificate ''
          tls ${cfg.domain_crt} ${cfg.domain_key}
        ''
        + lib.optionalString (cfg.certificateDir != null) ''
          tls ${cfg.certificateDir}/cert.pem ${cfg.certificateDir}/key.pem
        ''
        + (
          let
            proxy = "reverse_proxy ${cfg.address}:${toString cfg.port}";
          in
          if cfg.tailnetOnly then
            ''
              @outside not remote_ip ${lib.concatStringsSep " " tailnetRanges}
              handle @outside {
                abort
              }
              handle {
                ${proxy}
              }
            ''
          else
            ''
              ${proxy}
            ''
        );
    };
  };
}
