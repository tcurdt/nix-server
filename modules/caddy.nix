{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.my.caddy;
  group = config.services.caddy.group;
  q = lib.escapeShellArg;

  # prints a new passphrase, stores its hash and reloads caddy if it is running.
  # --if-missing only creates an unknown one so caddy can start on a fresh host.
  rotateBasicAuth =
    name: auth:
    pkgs.writeShellApplication {
      name = "rotate-caddy-${name}-secret";
      runtimeInputs = [
        config.services.caddy.package
        config.systemd.package
        pkgs.coreutils
        pkgs.gnused
      ];
      text = ''
        file=${q auth.file}

        case "''${1-}" in
          "") ifMissing= ;;
          --if-missing) ifMissing=1 ;;
          *)
            echo "usage: rotate-caddy-${name}-secret [--if-missing]" >&2
            exit 1
            ;;
        esac

        if [ "$(id -u)" -ne 0 ]; then
          echo "rotate-caddy-${name}-secret must run as root" >&2
          exit 1
        fi

        if [ -n "$ifMissing" ] && [ -s "$file" ]; then
          exit 0
        fi

        # 120 random bits as xxxx-xxxx-xxxx-xxxx-xxxx-xxxx
        passphrase=$(head -c 15 /dev/urandom | base32 | tr '[:upper:]' '[:lower:]' | sed 's/..../&-/g; s/-$//')

        dir=$(dirname "$file")
        install -d -m 0750 -o root -g ${q group} "$dir"
        tmp=$(mktemp "$dir/.secret.XXXXXX")
        trap 'rm -f "$tmp"' EXIT
        # via stdin, so the passphrase never shows up in the process list
        printf '%s\n' "$passphrase" | caddy hash-password --algorithm bcrypt >"$tmp"
        chown root:${q group} "$tmp"
        chmod 0640 "$tmp"
        mv "$tmp" "$file"

        if [ -z "$ifMissing" ]; then
          # caddy reload --force re-reads the {file.*} placeholder
          systemctl try-reload-or-restart caddy.service
          echo "user:       "${q auth.user}
          echo "passphrase: $passphrase"
        fi
      '';
    };
in
{
  options.services.my.caddy = {
    enable = lib.mkEnableOption "Caddy web edge";

    package = lib.mkPackageOption pkgs "caddy" { };

    acme = {
      email = lib.mkOption {
        type = lib.types.str;
        default = "tcurdt@vafer.org";
        description = "Email address used for ACME registration.";
      };
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Whether to open HTTP and HTTPS ports on all interfaces, including UDP
        for HTTP/3. Disable for VPN-only access and allow traffic on the VPN
        interface separately. This does not restrict Caddy's listen addresses.
      '';
    };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/run/secrets/caddy.env";
      description = ''
        Runtime environment file containing secrets such as DNS API tokens.
        Keep its contents out of the Nix store. DNS-01 also requires a Caddy
        package with the appropriate DNS provider plugin and DNS configuration.
      '';
    };

    globalConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Additional Caddy global options, for example an ACME DNS provider.";
    };

    virtualHosts = lib.mkOption {
      default = { };
      description = ''
        Caddy virtual host definitions registered by service modules.
        Caddy manages HTTPS certificates and HTTP redirects automatically.
      '';
      type = lib.types.attrsOf (
        lib.types.submodule {
          freeformType = lib.types.attrsOf lib.types.anything;
          # lines so multiple modules can contribute to the same host
          options.extraConfig = lib.mkOption {
            type = lib.types.lines;
            default = "";
          };
        }
      );
    };

    basicAuth = lib.mkOption {
      default = { };
      description = ''
        Generated basic auth credentials. Each gets a bcrypt hash file readable
        by caddy, seeded with an unknown passphrase on a fresh host, and a
        `rotate-caddy-<name>-secret` command that prints a new passphrase and
        reloads caddy. Reference it from a site:
          basic_auth { ''${user} {file.''${file}} }
      '';
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            user = lib.mkOption {
              type = lib.types.str;
              example = "files";
              description = "Basic auth user name.";
            };
            file = lib.mkOption {
              type = lib.types.str;
              example = "/secrets/caddy/files/secret";
              description = "Path of the bcrypt hash.";
            };
          };
        }
      );
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = lib.mapAttrsToList rotateBasicAuth cfg.basicAuth;

    # caddy rejects a config with an empty basic_auth hash, so seed one before
    # it is started or reloaded. activation runs on every switch and boot,
    # ahead of the unit reloads; a unit ordered before caddy would only run
    # when caddy (re)starts, not on the reload a deploy does.
    system.activationScripts = lib.mapAttrs' (
      name: auth:
      lib.nameValuePair "caddy-${name}-secret" {
        deps = [
          "users"
          "groups"
        ];
        text = "${lib.getExe (rotateBasicAuth name auth)} --if-missing";
      }
    ) cfg.basicAuth;

    services.caddy = {
      enable = true;
      package = lib.mkDefault cfg.package;
      email = cfg.acme.email;
      inherit (cfg)
        openFirewall
        environmentFile
        globalConfig
        virtualHosts
        ;
    };
  };
}
