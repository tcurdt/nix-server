{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.my.oidc;

  # desired state, without secret values
  state = pkgs.writeText "pocket-id-state.json" (
    builtins.toJSON {
      groups = lib.mapAttrsToList (name: g: {
        inherit name;
        friendlyName = g.displayName;
      }) cfg.groups;

      users = lib.mapAttrsToList (name: u: {
        username = name;
        inherit (u) email displayName groups;
        firstName = u.displayName;
        emailVerified = u.email != null;
        isAdmin = u.admin;
      }) cfg.users;

      clients = lib.mapAttrsToList (id: c: {
        inherit id;
        inherit (c)
          name
          callbackURLs
          launchURL
          skipConsent
          allowedGroups
          secretFile
          ;
        logoutCallbackURLs = [ ];
        isPublic = false;
        pkceEnabled = c.pkce;
        isGroupRestricted = c.allowedGroups != [ ];
      }) cfg.clients;
    }
  );

  provision = pkgs.writeShellScript "pocket-id-provision" ''
    set -euo pipefail
    state=${state}
    key=$(< "$CREDENTIALS_DIRECTORY/static-api-key")
    base=http://${cfg.address}:${toString cfg.port}/api

    api() {
      local method=$1 path=$2
      shift 2
      curl -fsSg --retry 30 --retry-connrefused --retry-delay 1 \
        -X "$method" -H "X-API-Key: $key" -H 'Content-Type: application/json' \
        "$base$path" "$@"
    }

    # groups: name -> id
    gids='{}'
    existing=$(api GET '/user-groups?pagination[limit]=1000')
    while read -r g; do
      name=$(jq -r .name <<<"$g")
      id=$(jq -r --arg n "$name" '.data[] | select(.name == $n) | .id' <<<"$existing")
      if [ -z "$id" ]; then
        id=$(api POST /user-groups -d "$g" | jq -r .id)
        echo "created group $name"
      else
        api PUT "/user-groups/$id" -d "$g" >/dev/null
      fi
      gids=$(jq -c --arg n "$name" --arg i "$id" '. + {($n): $i}' <<<"$gids")
    done < <(jq -c '.groups[]' "$state")

    # users: username -> id
    uids='{}'
    existing=$(api GET '/users?pagination[limit]=1000')
    while read -r u; do
      name=$(jq -r .username <<<"$u")
      body=$(jq -c 'del(.groups)' <<<"$u")
      id=$(jq -r --arg n "$name" '.data[] | select(.username == $n) | .id' <<<"$existing")
      if [ -z "$id" ]; then
        id=$(api POST /users -d "$body" | jq -r .id)
        echo "created user $name"
      else
        api PUT "/users/$id" -d "$body" >/dev/null
      fi
      uids=$(jq -c --arg n "$name" --arg i "$id" '. + {($n): $i}' <<<"$uids")
    done < <(jq -c '.users[]' "$state")

    # group membership is authoritative for declared groups
    while read -r name; do
      body=$(jq -c --arg g "$name" --argjson ids "$uids" \
        '{userIds: [.users[] | select(.groups | index($g)) | $ids[.username]]}' "$state")
      api PUT "/user-groups/$(jq -r --arg g "$name" '.[$g]' <<<"$gids")/users" -d "$body" >/dev/null
    done < <(jq -r '.groups[].name' "$state")

    # clients
    while read -r c; do
      id=$(jq -r .id <<<"$c")
      body=$(jq -c 'del(.allowedGroups, .secretFile)' <<<"$c")
      status=$(curl -sg -o /dev/null -w '%{http_code}' -H "X-API-Key: $key" "$base/oidc/clients/$id")
      case $status in
        404)
          api POST /oidc/clients -d "$body" >/dev/null
          echo "created client $id"
          ;;
        200) api PUT "/oidc/clients/$id" -d "$body" >/dev/null ;;
        *)
          echo "unexpected status $status for client $id" >&2
          exit 1
          ;;
      esac

      api PUT "/oidc/clients/$id/allowed-user-groups" \
        -d "$(jq -c --argjson ids "$gids" '{userGroupIds: [.allowedGroups[] | $ids[.]]}' <<<"$c")" >/dev/null

      # the secret file is the source of truth; pocket id only exposes a prefix
      file=$(jq -r .secretFile <<<"$c")
      secrets=$(api GET "/oidc/clients/$id/secrets")
      if ! jq -e --rawfile s "$file" \
        'any(.[]; .prefix as $p | .isActive and $p != "" and ($s | startswith($p)))' \
        <<<"$secrets" >/dev/null; then
        jq -cn --rawfile s "$file" '{secret: ($s | rtrimstr("\n"))}' \
          | api POST "/oidc/clients/$id/secrets" -d @- >/dev/null
        for old in $(jq -r '.[].id' <<<"$secrets"); do
          api DELETE "/oidc/clients/$id/secrets/$old" >/dev/null
        done
        echo "updated secret of client $id"
      fi
    done < <(jq -c '.clients[]' "$state")
  '';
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
      description = "Address Pocket ID listens on.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 1411;
      description = "Port Pocket ID listens on.";
    };

    # sudo sh -c 'openssl rand -hex 32 | tr -d "\n" > /secrets/pocket-id/secret.key'
    encryptionKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/pocket-id/secret.key";
      description = "File containing the Pocket ID encryption key.";
    };

    staticApiKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/secrets/pocket-id/static-api-key";
      description = "File containing the admin API key used for provisioning. Generated if missing.";
    };

    databaseConnectionString = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/pocket-id/pocket-id.db";
      description = "Pocket ID database connection string.";
    };

    extraSettings = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Extra Pocket ID settings merged over the module defaults.";
    };
  };

  config = lib.mkMerge [
    {
      services.my.oidc.issuers = lib.mapAttrs (_: _: cfg.url) cfg.clients;
    }

    (lib.mkIf (cfg.server != "") {
      services.my.oidc.implementation = "pocketid";
      services.my.oidc.provisionUnit = "pocket-id-provision.service";
      services.my.oidc.secrets.${cfg.staticApiKeyFile} = { };

      services.my.secrets.rotate.${cfg.staticApiKeyFile} = {
        generator = "oidc-secrets.service";
        restart = [
          "pocket-id.service"
          "pocket-id-provision.service"
        ];
      };

      services.pocket-id = {
        enable = true;

        settings = {
          APP_URL = cfg.url;
          HOST = cfg.address;
          PORT = cfg.port;
          TRUST_PROXY = true;
          ALLOW_OWN_ACCOUNT_EDIT = false;
          DB_CONNECTION_STRING = cfg.databaseConnectionString;
          VERSION_CHECK_DISABLED = true;
          ANALYTICS_DISABLED = true;
          ENCRYPTION_KEY_FILE = cfg.encryptionKeyFile;
        }
        // cfg.extraSettings;

        credentials.STATIC_API_KEY = cfg.staticApiKeyFile;
      };

      systemd.services = {
        pocket-id = {
          wants = [ "oidc-secrets.service" ];
          after = [ "oidc-secrets.service" ];
        };

        pocket-id-provision = {
          description = "Provision Pocket ID groups, users and clients";
          wantedBy = [ "multi-user.target" ];
          requires = [ "pocket-id.service" ];
          after = [ "pocket-id.service" ];
          path = [
            pkgs.curl
            pkgs.jq
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            LoadCredential = [ "static-api-key:${cfg.staticApiKeyFile}" ];
            ExecStart = provision;
          };
        };
      }
      // lib.genAttrs (lib.concatMap (c: c.services) (lib.attrValues cfg.clients)) (_: {
        wants = [ "pocket-id-provision.service" ];
        after = [ "pocket-id-provision.service" ];
      });

      services.my.caddy = {
        enable = true;
        virtualHosts.${cfg.server}.extraConfig = ''
          reverse_proxy ${cfg.address}:${toString cfg.port}
        ''
        + lib.optionalString (cfg.domain_crt != null) ''
          tls ${cfg.domain_crt} ${cfg.domain_key}
        '';
      };
    })
  ];
}
