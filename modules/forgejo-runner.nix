# Forgejo Actions runner, registered with a shared secret instead of a
# registration token. One runner process can serve several Forgejo instances
# (connections); they share the capacity, the podman and the host.
#
#   1. deploy the runner machine; it generates a token per connection if missing
#   2. add services.my.forgejo.runners.<name> on each Forgejo machine and deploy
#   3. just runner <machine>   (copies each token over, Forgejo registers it)
#
# Forgejo derives the runner UUID from the first 16 characters of the token.
# They are fixed per runner name, so the UUID is known here at eval time; the
# remaining 24 random hex characters are the actual secret, separate for each
# connection so one instance can't impersonate the runner on another.
{
  config,
  lib,
  pkgs,
  utils,
  ...
}:

let
  cfg = config.services.my.forgejo-runner;

  # public part of the token
  tokenPrefix = builtins.substring 0 16 (builtins.hashString "sha256" "forgejo-runner:${cfg.name}");

  # gouuid.FromBytes(token[:16]): the uuid bytes are the ascii codes of the prefix
  asciiHex = {
    "0" = "30";
    "1" = "31";
    "2" = "32";
    "3" = "33";
    "4" = "34";
    "5" = "35";
    "6" = "36";
    "7" = "37";
    "8" = "38";
    "9" = "39";
    "a" = "61";
    "b" = "62";
    "c" = "63";
    "d" = "64";
    "e" = "65";
    "f" = "66";
  };
  hex = lib.concatMapStrings (c: asciiHex.${c}) (lib.stringToCharacters tokenPrefix);
  part = start: len: builtins.substring start len hex;
  uuid = "${part 0 8}-${part 8 4}-${part 12 4}-${part 16 4}-${part 20 12}";

  allLabels =
    cfg.labels
    ++ lib.concatMap (c: lib.optionals (c.labels != null) c.labels) (lib.attrValues cfg.connections);
  hasContainerLabels = lib.any (l: lib.hasInfix ":docker" l) allLabels;
  # the upstream module escapes the instance name, home-ber -> home\x2dber
  runnerService = "forgejo-runner-${utils.escapeSystemdPath cfg.name}";
  runnerUnit = "${runnerService}.service";

  user = "forgejo-runner";
  podman = config.virtualisation.podman.package;
  podmanDir = "/run/forgejo-runner-podman";
  podmanSocket = "${podmanDir}/podman.sock";
  podmanUrl = "unix://${podmanSocket}";
in
{
  options.services.my.forgejo-runner = {
    enable = lib.mkEnableOption "a Forgejo Actions runner";

    name = lib.mkOption {
      type = lib.types.str;
      default = config.networking.hostName;
      description = "Runner name; must match services.my.forgejo.runners.<name> on the Forgejo machines.";
    };

    connections = lib.mkOption {
      example = {
        public.url = "https://git.example.org/";
        home = {
          url = "https://git.home/";
          labels = [ "nix:host" ];
        };
      };
      description = "Forgejo instances the runner takes jobs from, keyed by a connection name.";
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options = {
              url = lib.mkOption {
                type = lib.types.str;
                example = "https://git.example.org/";
                description = "Forgejo instance. `just runner` finds the machine whose services.my.forgejo.url matches.";
              };

              tokenFile = lib.mkOption {
                type = lib.types.str;
                default = "/secrets/forgejo-runner/${name}";
                description = "File with the 40 character runner token for this instance. Generated if missing.";
              };

              labels = lib.mkOption {
                type = lib.types.nullOr (lib.types.listOf lib.types.str);
                default = null;
                description = "Labels offered to this instance. Null uses services.my.forgejo-runner.labels.";
              };
            };
          }
        )
      );
    };

    labels = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "nix:host"
        "native:host"
        "docker:docker://node:26-trixie"
        "ubuntu-latest:docker://node:26-trixie"
      ];
      description = ''
        Labels mapping `runs-on` to an environment. `:host` labels run directly on
        this machine with hostPackages, `:docker` labels run in containers of a
        rootless podman. Both run as the unprivileged ${user} user.
      '';
    };

    shareContainerEngine = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Let jobs use the runner's rootless podman, so images and build layers are
        cached across jobs. `:host` jobs get the docker cli with DOCKER_HOST set.
        Container jobs opt in per job by mounting the socket at the same path:

            container:
              volumes:
                - ${podmanSocket}:${podmanSocket}

        The socket only gives what the ${user} user has, not root.
      '';
    };

    capacity = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = "Number of jobs run at the same time.";
    };

    pruneAt = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "weekly";
      description = "systemd calendar expression for pruning images and build cache unused for a week. Null disables it.";
    };

    hostPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = with pkgs; [
        bash
        coreutils
        curl
        findutils
        gawk
        git
        gnugrep
        gnused
        gnutar
        gzip
        jq
        nix
        nodejs
        openssh
        xz
      ];
      description = "Packages available to `:host` jobs. nodejs is needed by most actions.";
    };

    uuid = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = uuid;
      description = "Derived runner UUID.";
    };

    unit = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = runnerUnit;
      description = "systemd unit of the runner.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = cfg.connections != { };
            message = "services.my.forgejo-runner.connections is empty.";
          }
          {
            assertion = lib.allUnique (lib.mapAttrsToList (_: c: c.tokenFile) cfg.connections);
            message = "services.my.forgejo-runner.connections need separate token files.";
          }
        ];

        # a static user instead of the module's DynamicUser: rootless podman
        # needs subordinate uid ranges, and the podman api runs as the same user
        users.users.${user} = {
          isSystemUser = true;
          group = user;
          home = "/var/lib/forgejo-runner";
          autoSubUidGidRange = true;
        };
        users.groups.${user} = { };

        systemd.services.forgejo-runner-token = {
          description = "Generate the Forgejo runner token";
          requiredBy = [ runnerUnit ];
          before = [ runnerUnit ];
          path = [ pkgs.openssl ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = lib.concatMapStrings (c: ''
            f=${lib.escapeShellArg c.tokenFile}
            if [ ! -s "$f" ]; then
              mkdir -p "$(dirname "$f")"
              (umask 077 && printf '%s%s' ${tokenPrefix} "$(openssl rand -hex 12)" > "$f")
              echo "generated $f, register it with: just runner ${config.networking.hostName}"
            fi
            case $(cat "$f") in
              ${tokenPrefix}????????????????????????) ;;
              *)
                echo "$f does not belong to runner ${cfg.name}, delete it to generate a new one" >&2
                exit 1
                ;;
            esac
            chown root:root "$f"
            chmod 0600 "$f"
          '') (lib.attrValues cfg.connections);
        };

        services.forgejo-runner.instances.${cfg.name} = {
          enable = true;
          hostPackages =
            cfg.hostPackages
            ++ lib.optional (cfg.shareContainerEngine && hasContainerLabels) pkgs.docker-client;

          # never the rootful podman or docker groups; this also drops the
          # module's container label assertion, which only knows rootful engines
          runtimes = {
            docker = false;
            podman = false;
          };

          settings = {
            runner = {
              inherit (cfg) labels capacity;
              # host jobs don't inherit the runner's environment
              envs = lib.mkIf (cfg.shareContainerEngine && hasContainerLabels) {
                DOCKER_HOST = podmanUrl;
              };
            };
            container = {
              # don't hand the socket to job containers unasked
              docker_host = "-";
              valid_volumes = lib.optional (cfg.shareContainerEngine && hasContainerLabels) podmanSocket;
              # rootless containers on a bridge can't reach the cache proxy on
              # the host address, nor tailnet dns. still no root and no host files.
              network = "host";
              # jobs share the image store, so a job could retag a job image;
              # always resolve the label's image from the registry
              force_pull = true;
            };
            server.connections = lib.mapAttrs (
              _: c:
              {
                inherit (c) url;
                inherit uuid;
                token = null;
              }
              // lib.optionalAttrs (c.labels != null) { inherit (c) labels; }
            ) cfg.connections;
          };
          # read by systemd via LoadCredential
          secrets.server.connections = lib.mapAttrs (_: c: { token_url = c.tokenFile; }) cfg.connections;
        };

        systemd.services.${runnerService} = {
          # unregistered runners fail to connect; keep retrying until `just runner` was run
          startLimitIntervalSec = 0;
          serviceConfig = {
            RestartSec = lib.mkForce 30;
            DynamicUser = lib.mkForce false;
            User = user;
            Group = user;
          };
        };
      }

      (lib.mkIf hasContainerLabels {
        # images, policy.json and the newuidmap wrappers; the rootful socket
        # stays root only, the runner never gets its group
        virtualisation.podman.enable = true;

        systemd.services.forgejo-runner-podman = {
          description = "Rootless podman API for the Forgejo runner";
          requiredBy = [ runnerUnit ];
          before = [ runnerUnit ];
          # newuidmap/newgidmap setuid wrappers
          path = [ "/run/wrappers" ];
          environment = {
            HOME = "/var/lib/forgejo-runner-podman";
            XDG_RUNTIME_DIR = podmanDir;
          };
          serviceConfig = {
            User = user;
            Group = user;
            StateDirectory = "forgejo-runner-podman";
            RuntimeDirectory = "forgejo-runner-podman";
            RuntimeDirectoryMode = "0700";
            # rootless podman manages the containers' cgroups itself
            Delegate = true;
            KillMode = "mixed";
            ExecStart = "${lib.getExe podman} --cgroup-manager=cgroupfs system service --time=0 ${podmanUrl}";
            ExecStartPost = pkgs.writeShellScript "forgejo-runner-podman-wait" ''
              for _ in $(${pkgs.coreutils}/bin/seq 100); do
                [ -S ${podmanSocket} ] && exit 0
                ${pkgs.coreutils}/bin/sleep 0.1
              done
              echo "${podmanSocket} did not appear" >&2
              exit 1
            '';
            Restart = "on-failure";
          };
        };

        systemd.services.${runnerService} = {
          after = [ "forgejo-runner-podman.service" ];
          environment.DOCKER_HOST = podmanUrl;
        };

        systemd.services.forgejo-runner-podman-prune = lib.mkIf (cfg.pruneAt != null) {
          description = "Prune the Forgejo runner's podman images and build cache";
          startAt = cfg.pruneAt;
          requires = [ "forgejo-runner-podman.service" ];
          after = [ "forgejo-runner-podman.service" ];
          serviceConfig = {
            Type = "oneshot";
            User = user;
            Group = user;
            ExecStart = "${lib.getExe podman} --url ${podmanUrl} system prune --all --force --filter until=168h";
          };
        };
      })
    ]
  );
}
