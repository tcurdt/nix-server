{
  config,
  lib,
  pkgs,
  ...
}:

# https://garagehq.deuxfleurs.fr/documentation/reference-manual/configuration/
#
# S3 compatible object storage. The RPC port is bound on all interfaces, the
# firewall only lets it through on tailscale0. S3 and admin API stay on
# localhost unless s3Address says otherwise.
#
# the seed node generates the rpc secret, assigns itself and applies layout
# version 1. every other node gets the secret from the seed and joins with
#   just garage-join <machine>
# replicationFactor must be the same on all nodes and fixed before data is written.

let
  cfg = config.services.my.garage;
  q = lib.escapeShellArg;
  credDir = "/run/credentials/garage.service";

  bucketName = lib.types.strMatching "[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]";

  secretFiles = [
    {
      file = cfg.adminTokenFile;
      gen = "openssl rand -hex 32";
    }
  ]
  ++ lib.optional cfg.seed {
    file = cfg.rpcSecretFile;
    gen = "openssl rand -hex 32";
  }
  ++ lib.concatLists (
    lib.mapAttrsToList (_: k: [
      {
        file = k.accessKeyFile;
        gen = "printf 'GK%s' \"$(openssl rand -hex 12)\"";
      }
      {
        file = k.secretKeyFile;
        gen = "openssl rand -hex 32";
      }
    ]) cfg.keys
  );
in
{
  options.services.my.garage = {
    enable = lib.mkEnableOption "garage";

    package = lib.mkPackageOption pkgs "garage_2" { };

    metadataDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/garage/meta";
      description = "Metadata directory. Should be on a fast disk.";
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/garage/data";
      description = "Directory for the data blocks.";
    };

    replicationFactor = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1;
      description = "Number of copies of each object. Same on all nodes, and cannot be changed easily once data is written.";
    };

    region = lib.mkOption {
      type = lib.types.str;
      default = "garage";
      description = "S3 region name clients have to use.";
    };

    s3Address = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      example = "[::]";
      description = "Address the S3 API listens on.";
    };

    s3Port = lib.mkOption {
      type = lib.types.port;
      default = 3900;
      description = "Port of the S3 API.";
    };

    rpcPort = lib.mkOption {
      type = lib.types.port;
      default = 3901;
      description = "Port for traffic between the nodes. Listens on all interfaces.";
    };

    adminPort = lib.mkOption {
      type = lib.types.port;
      default = 3903;
      description = "Port of the admin API and /metrics, on localhost.";
    };

    rpcPublicAddrSubnet = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "100.64.0.0/10";
      description = "Announce the address from this subnet to other nodes. Defaults to the tailnet.";
    };

    bootstrapPeers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "563e1ac825ee3323aa441e72c26d1030d6d4414aeb3dd25287c531e7fc2bc95d@app.tail.example.org:3901"
      ];
      description = "Nodes to connect to on start, as <node id>@<host>:<rpc port>.";
    };

    rpcSecretFile = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/garage/rpc-secret";
      description = "File with the 32 byte hex secret shared by all nodes. Generated on the seed, copied by `just garage-join`.";
    };

    adminTokenFile = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/garage/admin-token";
      description = "File with the admin API token. Generated when missing.";
    };

    seed = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        The node a new cluster starts from: it generates the rpc secret, and assigns
        itself and applies the first layout when there is none yet. Exactly one per cluster.
      '';
    };

    zone = lib.mkOption {
      type = lib.types.str;
      default = config.networking.hostName;
      description = "Zone of this node in the layout.";
    };

    capacity = lib.mkOption {
      type = lib.types.ints.positive;
      default = 100 * 1000 * 1000 * 1000;
      description = "Capacity in bytes of this node in the layout. Weights the data placement, not enforced.";
    };

    buckets = lib.mkOption {
      type = lib.types.listOf bucketName;
      default = [ ];
      example = [ "openobserve" ];
      description = "Buckets to create when missing. Never deleted.";
    };

    keys = lib.mkOption {
      default = { };
      description = "Access keys to import when missing, keyed by name. Never deleted.";
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options = {
              accessKeyFile = lib.mkOption {
                type = lib.types.str;
                default = "/secrets/garage/keys/${name}/access-key";
                description = "File with the access key id (GK followed by 24 hex chars). Generated when missing.";
              };

              secretKeyFile = lib.mkOption {
                type = lib.types.str;
                default = "/secrets/garage/keys/${name}/secret-key";
                description = "File with the secret key (64 hex chars). Generated when missing.";
              };

              buckets = lib.mkOption {
                type = lib.types.listOf bucketName;
                default = [ ];
                description = "Buckets this key may read and write.";
              };
            };
          }
        )
      );
    };

    settings = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Extra garage.toml settings merged over the module defaults.";
    };

    endpoint = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default =
        let
          host =
            if
              lib.elem cfg.s3Address [
                "0.0.0.0"
                "[::]"
              ]
            then
              "127.0.0.1"
            else
              cfg.s3Address;
        in
        "http://${host}:${toString cfg.s3Port}";
      description = "Derived local S3 endpoint.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.all (b: lib.elem b cfg.buckets) (
          lib.concatMap (k: k.buckets) (lib.attrValues cfg.keys)
        );
        message = "services.my.garage.keys: every bucket a key is allowed on must be in services.my.garage.buckets.";
      }
    ];

    services.garage = {
      enable = true;
      package = cfg.package;
      settings = lib.recursiveUpdate (
        {
          metadata_dir = cfg.metadataDir;
          data_dir = cfg.dataDir;
          replication_factor = cfg.replicationFactor;

          rpc_bind_addr = "[::]:${toString cfg.rpcPort}";
          rpc_secret_file = "${credDir}/rpc-secret";
          bootstrap_peers = cfg.bootstrapPeers;

          s3_api = {
            api_bind_addr = "${cfg.s3Address}:${toString cfg.s3Port}";
            s3_region = cfg.region;
          };

          admin = {
            api_bind_addr = "127.0.0.1:${toString cfg.adminPort}";
            admin_token_file = "${credDir}/admin-token";
          };
        }
        // lib.optionalAttrs (cfg.rpcPublicAddrSubnet != null) {
          rpc_public_addr_subnet = cfg.rpcPublicAddrSubnet;
        }
      ) cfg.settings;
    };

    systemd.services.garage-secrets = {
      description = "Generate missing garage secrets";
      path = [
        pkgs.coreutils
        pkgs.openssl
      ];
      serviceConfig.Type = "oneshot";
      script = ''
        set -euo pipefail
        umask 077
        gen() {
          local file=$1
          shift
          [ -s "$file" ] && return 0
          mkdir -p "$(dirname "$file")"
          "$@" | tr -d '\n' >"$file.tmp"
          mv "$file.tmp" "$file"
          echo "generated $file"
        }
        ${lib.concatMapStrings (s: ''
          gen ${q s.file} sh -c ${q s.gen}
        '') secretFiles}
      '';
    };

    systemd.services.garage = {
      # other nodes wait for the secret from the seed, see `just garage-join`
      unitConfig.ConditionPathExists = lib.mkIf (!cfg.seed) cfg.rpcSecretFile;
      requires = [ "garage-secrets.service" ];
      after = [
        "garage-secrets.service"
      ]
      ++ lib.optional config.services.tailscale.enable "tailscaled.service";
      wants = lib.optional config.services.tailscale.enable "tailscaled.service";
      serviceConfig = {
        LoadCredential = [
          "rpc-secret:${cfg.rpcSecretFile}"
          "admin-token:${cfg.adminTokenFile}"
        ];
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    # buckets and keys through the admin API, re-run when the config changes
    systemd.services.garage-provision = {
      description = "Provision garage layout, buckets and keys";
      unitConfig.ConditionPathExists = lib.mkIf (!cfg.seed) cfg.rpcSecretFile;
      requires = [ "garage.service" ];
      after = [ "garage.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [
        pkgs.coreutils
        pkgs.curl
        pkgs.jq
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "garage-provision";
        RuntimeDirectoryMode = "0700";
      };
      script = ''
        set -euo pipefail
        api=http://127.0.0.1:${toString cfg.adminPort}/v2
        dir=$RUNTIME_DIRECTORY

        # the token goes through a file, so it never shows up in the process list
        (umask 077; printf 'Authorization: Bearer %s\n' "$(tr -d '\n' <${q cfg.adminTokenFile})" >"$dir/auth")

        # call METHOD PATH [curl args], prints the http status, body in $dir/out
        call() {
          local method=$1 path=$2
          shift 2
          curl -sS -o "$dir/out" -w '%{http_code}' -X "$method" \
            -H @"$dir/auth" -H 'Content-Type: application/json' "$api/$path" "$@"
        }

        # like call, but prints the body and fails on anything but 2xx
        req() {
          local code
          code=$(call "$@")
          if [[ $code != 2* ]]; then
            echo "$1 $2 failed with $code: $(cat "$dir/out")" >&2
            return 1
          fi
          cat "$dir/out"
        }

        for _ in $(seq 30); do
          if [ "$(call GET GetClusterStatus 2>/dev/null)" = 200 ]; then break; fi
          sleep 1
        done
        req GET GetClusterStatus >/dev/null

        version=$(req GET GetClusterLayout | jq .version)
        ${lib.optionalString cfg.seed ''
          if [ "$version" = 0 ]; then
            id=$(req GET 'GetNodeInfo?node=self' | jq -r '.success | to_entries[0].value.nodeId')
            echo "assigning node $id to zone ${cfg.zone}"
            jq -nc --arg id "$id" --arg zone ${q cfg.zone} --argjson capacity ${toString cfg.capacity} \
              '{roles: [{id: $id, zone: $zone, capacity: $capacity, tags: []}]}' \
              | req POST UpdateClusterLayout --data @- >/dev/null
            req POST ApplyClusterLayout --data '{"version": 1}' >/dev/null
            version=1
          fi
        ''}
        if [ "$version" = 0 ]; then
          echo "no cluster layout yet, skipping buckets and keys" >&2
          echo "assign nodes with 'garage layout assign' and 'garage layout apply', then restart garage-provision" >&2
          exit 0
        fi

        bucket_id() {
          req GET "GetBucketInfo?globalAlias=$1" | jq -r .id
        }

        for bucket in ${lib.escapeShellArgs cfg.buckets}; do
          code=$(call GET "GetBucketInfo?globalAlias=$bucket")
          if [ "$code" = 404 ]; then
            echo "creating bucket $bucket"
            jq -nc --arg b "$bucket" '{globalAlias: $b}' | req POST CreateBucket --data @- >/dev/null
          elif [ "$code" != 200 ]; then
            echo "GetBucketInfo $bucket failed with $code: $(cat "$dir/out")" >&2
            exit 1
          fi
        done

        ${lib.concatStrings (
          lib.mapAttrsToList (name: k: ''
            id=$(tr -d '\n' <${q k.accessKeyFile})
            code=$(call GET "GetKeyInfo?id=$id")
            if [ "$code" = 404 ]; then
              echo "importing key ${name}"
              jq -nc --rawfile k ${q k.accessKeyFile} --rawfile s ${q k.secretKeyFile} --arg n ${q name} \
                '{accessKeyId: ($k | rtrimstr("\n")), secretAccessKey: ($s | rtrimstr("\n")), name: $n}' \
                | req POST ImportKey --data @- >/dev/null
            elif [ "$code" != 200 ]; then
              echo "GetKeyInfo ${name} failed with $code: $(cat "$dir/out")" >&2
              exit 1
            fi
            for bucket in ${lib.escapeShellArgs k.buckets}; do
              jq -nc --arg b "$(bucket_id "$bucket")" --arg k "$id" \
                '{bucketId: $b, accessKeyId: $k, permissions: {read: true, write: true, owner: false}}' \
                | req POST AllowBucketKey --data @- >/dev/null
            done
          '') cfg.keys
        )}
        echo "garage provisioned"
      '';
    };
  };
}
