# Certificates via https://github.com/tcurdt/acme-dns-client
#
# A daily timer opens port 53, lets acme-dns-client answer the DNS-01
# challenges itself, and closes the port again. The client only renews
# certificates close to expiry, so most runs do nothing.
#
# The first run prints the delegation records it expects if they are missing:
#   systemctl start acme-dns-client && journalctl -u acme-dns-client
#
# Try against Let's Encrypt staging without touching the live files:
#   acme-dns-client --config /etc/acme-dns-client/<name>.toml --staging --output-dir /tmp/acme-staging
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  cfg = config.services.my.acme-dns-client;
  toml = pkgs.formats.toml { };
  q = lib.escapeShellArg;

  certs = lib.attrValues cfg.certs;
  configPath = c: "/etc/acme-dns-client/${c.name}.toml";
  reloadUnits = lib.unique (lib.concatMap (c: c.reload) certs);

  # cert.pem and key.pem readable by the consuming group, account.key.pem stays root only
  fixPermissions = c: ''
    if [ -e ${q "${c.directory}/cert.pem"} ] && [ -e ${q "${c.directory}/key.pem"} ]; then
      chown root:${q c.group} ${q "${c.directory}/cert.pem"} ${q "${c.directory}/key.pem"}
      chmod 0640 ${q "${c.directory}/cert.pem"} ${q "${c.directory}/key.pem"}
    fi
  '';

  renew = pkgs.writeShellApplication {
    name = "acme-dns-client-renew";
    runtimeInputs = [
      cfg.package
      config.networking.firewall.package
      config.systemd.package
      pkgs.coreutils
    ];
    text = ''
      rule() {
        local ipt=$1 op=$2 proto=$3
        "$ipt" -w "$op" nixos-fw -p "$proto" --dport 53 \
          -m comment --comment acme-dns-client -j nixos-fw-accept
      }

      close() {
        for ipt in iptables ip6tables; do
          for proto in udp tcp; do
            # also removes leftovers of an earlier run that was killed
            while rule "$ipt" -D "$proto" 2>/dev/null; do :; done
          done
        done
      }

      open() {
        for ipt in iptables ip6tables; do
          for proto in udp tcp; do
            rule "$ipt" -I "$proto" || [ "$ipt" = ip6tables ]
          done
        done
      }

      trap close EXIT
      close
      open
      echo "opened port 53"

      failed=0
      ${lib.concatMapStrings (c: ''
        echo "checking ${c.name}"
        # --domain is mandatory on the command line, the TOML domains alone are rejected
        if ! acme-dns-client --config ${q (configPath c)} ${
          lib.concatMapStringsSep " " (d: "--domain ${q d}") c.domains
        }; then
          echo "${c.name}: acme-dns-client failed" >&2
          failed=1
        fi
        ${fixPermissions c}
      '') certs}

      close
      trap - EXIT
      echo "closed port 53"

      ${lib.concatMapStrings (u: ''
        systemctl try-reload-or-restart ${q u} || failed=1
      '') reloadUnits}

      exit "$failed"
    '';
  };
in
{
  options.services.my.acme-dns-client = {
    package = lib.mkOption {
      type = lib.types.package;
      default = inputs.acme-dns-client.packages.${pkgs.stdenv.hostPlatform.system}.default;
      defaultText = lib.literalExpression "inputs.acme-dns-client.packages.\${system}.default";
      description = "acme-dns-client package.";
    };

    email = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "ACME account email.";
    };

    providerUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://acme-v02.api.letsencrypt.org/directory";
      description = "ACME directory URL.";
    };

    listen = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0:53";
      description = "Address the challenge DNS server binds to while running.";
    };

    startAt = lib.mkOption {
      type = lib.types.str;
      default = "daily";
      description = "systemd calendar expression for renewal runs.";
    };

    certs = lib.mkOption {
      default = { };
      description = "Certificates to obtain, keyed by name.";
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options = {
              name = lib.mkOption {
                type = lib.types.str;
                default = name;
                readOnly = true;
                internal = true;
              };

              domains = lib.mkOption {
                type = lib.types.nonEmptyListOf lib.types.str;
                default = [ name ];
                description = "Domains on the certificate, wildcards allowed.";
              };

              directory = lib.mkOption {
                type = lib.types.str;
                default = "/secrets/letsencrypt/${name}";
                description = "Where cert.pem, key.pem and the ACME account key live.";
              };

              group = lib.mkOption {
                type = lib.types.str;
                default = "root";
                description = "Group allowed to read cert.pem and key.pem.";
              };

              reload = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                example = [ "caddy.service" ];
                description = "Units reloaded after every run. They also wait for the first-boot placeholder.";
              };

              settings = lib.mkOption {
                type = toml.type;
                default = { };
                example = {
                  retries = 3;
                  timeout = 120;
                };
                description = "Extra acme-dns-client TOML settings.";
              };
            };
          }
        )
      );
    };
  };

  config = lib.mkIf (cfg.certs != { }) {
    assertions = [
      {
        assertion = config.networking.firewall.enable && !config.networking.nftables.enable;
        message = "services.my.acme-dns-client opens port 53 through the iptables firewall.";
      }
    ];

    environment.systemPackages = [ cfg.package ];

    environment.etc = lib.listToAttrs (
      map (
        c:
        lib.nameValuePair "acme-dns-client/${c.name}.toml" {
          source = toml.generate "acme-dns-client-${c.name}.toml" (
            {
              provider_url = cfg.providerUrl;
              output_dir = c.directory;
              listen = cfg.listen;
              domains = c.domains;
            }
            // lib.optionalAttrs (cfg.email != null) { inherit (cfg) email; }
            // c.settings
          );
        }
      ) certs
    );

    systemd.tmpfiles.rules = map (c: "d ${c.directory} 0750 root ${c.group} - -") certs;

    systemd.services.acme-dns-client = {
      description = "Renew certificates with acme-dns-client";
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "firewall.service"
      ];
      startAt = cfg.startAt;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe renew;
        UMask = "0077";
      };
    };

    systemd.timers.acme-dns-client.timerConfig = {
      Persistent = true;
      RandomizedDelaySec = "1h";
    };

    # the consumers refuse to start without the files, give them a short lived
    # self-signed one; it expires right away so the next run replaces it.
    # an activation script, a switch reloads units before it starts new ones
    system.activationScripts.acme-dns-client-placeholder = {
      deps = [
        "users"
        "groups"
      ];
      text = lib.concatMapStrings (c: ''
        if [ ! -s ${q "${c.directory}/cert.pem"} ] || [ ! -s ${q "${c.directory}/key.pem"} ]; then
          install -d -m 0750 -o root -g ${q c.group} ${q c.directory}
          (
            umask 077
            ${lib.getExe pkgs.openssl} req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
              -subj ${q "/CN=${lib.head c.domains}"} \
              -addext ${q "subjectAltName=${lib.concatMapStringsSep "," (d: "DNS:${d}") c.domains}"} \
              -keyout ${q "${c.directory}/key.pem"} -out ${q "${c.directory}/cert.pem"} 2>/dev/null
          ) && echo "acme-dns-client: created placeholder for ${c.name}"
        fi
        ${fixPermissions c}
      '') certs;
    };
  };
}
