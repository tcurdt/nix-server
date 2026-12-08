{
  config,
  lib,
  pkgs,
  ...
}:

# https://openobserve.ai/docs/environment-variables/
#
# Logs, metrics and traces over OTLP, stored as parquet in S3. Only the
# sqlite metadata and the write ahead log stay in /var/lib/openobserve.
#
# OTLP, with basic auth (root email and /secrets/openobserve/root-password):
#   http: http://<host>:5080/api/default   (/v1/traces, /v1/metrics, /v1/logs appended by the SDK)
#   grpc: <host>:5081                       (header organization: default)
#
# Grafana can read the metrics as a Prometheus datasource:
#   url: <url>/api/default/prometheus, basic auth

let
  cfg = config.services.my.openobserve;
  q = lib.escapeShellArg;
  hasDomainCertificate = cfg.domain_crt != null && cfg.domain_key != null;
  useS3 = cfg.storage == "s3";
  localHost = if cfg.address == "0.0.0.0" then "127.0.0.1" else cfg.address;

  tailnetRanges = [
    "100.64.0.0/10"
    "fd7a:115c:a1e0::/48"
  ];

  start = pkgs.writeShellScript "openobserve-start" ''
    set -euo pipefail
    ZO_ROOT_USER_PASSWORD=$(<"$CREDENTIALS_DIRECTORY/root-password")
    export ZO_ROOT_USER_PASSWORD
    ${lib.optionalString useS3 ''
      ZO_S3_ACCESS_KEY=$(<"$CREDENTIALS_DIRECTORY/s3-access-key")
      ZO_S3_SECRET_KEY=$(<"$CREDENTIALS_DIRECTORY/s3-secret-key")
      export ZO_S3_ACCESS_KEY ZO_S3_SECRET_KEY
    ''}
    exec ${lib.getExe cfg.package}
  '';
in
{
  imports = [
    ./caddy.nix
  ];

  options.services.my.openobserve = {
    enable = lib.mkEnableOption "openobserve";

    package = lib.mkPackageOption pkgs "openobserve" { };

    server = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "otel.tail.example.org";
      description = "Server name for the web UI and OTLP over https. Null disables Caddy registration.";
    };

    address = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0";
      description = "Address OpenObserve listens on. The firewall only lets tailscale0 through.";
    };

    httpPort = lib.mkOption {
      type = lib.types.port;
      default = 5080;
      description = "Port of the web UI, API and OTLP over http.";
    };

    grpcPort = lib.mkOption {
      type = lib.types.port;
      default = 5081;
      description = "Port of OTLP over grpc.";
    };

    domain_crt = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Path to a pre-existing TLS certificate. Must be set together with domain_key.";
    };

    domain_key = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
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
      description = "Drop requests to the Caddy virtual host not coming from Tailscale addresses.";
    };

    rootEmail = lib.mkOption {
      type = lib.types.str;
      default = "root@${if cfg.server == null then "example.org" else cfg.server}";
      description = "Login of the root user, created on first start. Must look like a real address.";
    };

    # generated when missing; only read on first start, change it in the UI after that
    rootPasswordFile = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/openobserve/root-password";
      description = "File with the root user's initial password.";
    };

    retentionDays = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Days to keep data before the compactor deletes it.";
    };

    storage = lib.mkOption {
      type = lib.types.enum [
        "s3"
        "disk"
      ];
      default = "s3";
      description = "Where to keep the parquet files.";
    };

    s3 = {
      endpoint = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "http://127.0.0.1:3900";
        description = "S3 endpoint URL. Empty means AWS.";
      };

      region = lib.mkOption {
        type = lib.types.str;
        default = "us-east-1";
        description = "S3 region.";
      };

      bucket = lib.mkOption {
        type = lib.types.str;
        default = "openobserve";
        description = "S3 bucket.";
      };

      prefix = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Key prefix inside the bucket.";
      };

      accessKeyFile = lib.mkOption {
        type = lib.types.str;
        default = "/secrets/openobserve/s3-access-key";
        description = "File with the S3 access key id.";
      };

      secretKeyFile = lib.mkOption {
        type = lib.types.str;
        default = "/secrets/openobserve/s3-secret-key";
        description = "File with the S3 secret key.";
      };
    };

    settings = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        ZO_MEMORY_CACHE_MAX_SIZE = "512";
      };
      description = "Extra ZO_* environment variables merged over the module defaults.";
    };

    url = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default =
        if cfg.server == null then
          "http://${localHost}:${toString cfg.httpPort}"
        else
          "https://${cfg.server}";
      description = "Derived URL of the web UI.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = (cfg.domain_crt == null) == (cfg.domain_key == null);
        message = "services.my.openobserve.domain_crt and domain_key must be set together.";
      }
      {
        assertion = !(hasDomainCertificate && cfg.certificateDir != null);
        message = "services.my.openobserve: set either domain_crt/domain_key or certificateDir, not both.";
      }
    ];

    systemd.tmpfiles.rules = lib.optionals hasDomainCertificate [
      "z ${cfg.domain_crt} 0644 root ${config.services.caddy.group} - -"
      "z ${cfg.domain_key} 0640 root ${config.services.caddy.group} - -"
    ];

    systemd.services.openobserve-secrets = {
      description = "Generate missing openobserve secrets";
      path = [
        pkgs.coreutils
        pkgs.openssl
      ];
      serviceConfig.Type = "oneshot";
      script = ''
        set -euo pipefail
        umask 077
        file=${q cfg.rootPasswordFile}
        if [ ! -s "$file" ]; then
          mkdir -p "$(dirname "$file")"
          # the policy wants lower, upper, digit and special
          printf 'Oo1-%s' "$(openssl rand -hex 16)" >"$file.tmp"
          mv "$file.tmp" "$file"
          echo "generated $file"
        fi
      '';
    };

    systemd.services.openobserve = {
      description = "OpenObserve";
      wantedBy = [ "multi-user.target" ];
      requires = [ "openobserve-secrets.service" ];
      wants = [
        "network-online.target"
      ]
      ++ lib.optional config.services.garage.enable "garage-provision.service";
      after = [
        "network-online.target"
        "openobserve-secrets.service"
      ]
      ++ lib.optional config.services.garage.enable "garage-provision.service";

      environment = {
        ZO_DATA_DIR = "/var/lib/openobserve/";
        ZO_HTTP_ADDR = cfg.address;
        ZO_HTTP_PORT = toString cfg.httpPort;
        ZO_GRPC_ADDR = cfg.address;
        ZO_GRPC_PORT = toString cfg.grpcPort;
        ZO_WEB_URL = cfg.url;
        ZO_ROOT_USER_EMAIL = cfg.rootEmail;
        ZO_LOCAL_MODE = "true";
        ZO_LOCAL_MODE_STORAGE = cfg.storage;
        ZO_COMPACT_DATA_RETENTION_DAYS = toString cfg.retentionDays;
        ZO_TELEMETRY = "false";
      }
      // lib.optionalAttrs useS3 {
        ZO_S3_PROVIDER = "s3";
        ZO_S3_SERVER_URL = cfg.s3.endpoint;
        ZO_S3_REGION_NAME = cfg.s3.region;
        ZO_S3_BUCKET_NAME = cfg.s3.bucket;
        ZO_S3_BUCKET_PREFIX = cfg.s3.prefix;
      }
      // cfg.settings;

      serviceConfig = {
        ExecStart = start;
        DynamicUser = true;
        StateDirectory = "openobserve";
        StateDirectoryMode = "0700";
        WorkingDirectory = "/var/lib/openobserve";
        LoadCredential = [
          "root-password:${cfg.rootPasswordFile}"
        ]
        ++ lib.optionals useS3 [
          "s3-access-key:${cfg.s3.accessKeyFile}"
          "s3-secret-key:${cfg.s3.secretKeyFile}"
        ];
        Restart = "on-failure";
        RestartSec = 5;
        LimitNOFILE = 65536;

        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
      };
    };

    services.my.caddy = lib.mkIf (cfg.server != null) {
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
            proxy = "reverse_proxy ${localHost}:${toString cfg.httpPort}";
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
