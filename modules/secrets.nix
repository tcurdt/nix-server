# Registry of generated secrets plus a `rotate-secrets` command for root.
#
# A secret is rotated by moving its file aside, restarting the unit that
# generates it when missing, restarting the units that consume it and finally
# running its postRotate hook (with $old pointing at the previous value).
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.my.secrets;

  entries = lib.mapAttrsToList (file: s: s // { inherit file; }) cfg.rotate;
  q = lib.escapeShellArg;

  rotateSecrets = pkgs.writeShellApplication {
    name = "rotate-secrets";
    runtimeInputs = [
      pkgs.coreutils
      config.systemd.package
    ];
    text = ''
      files=(${lib.concatMapStringsSep " " (e: q e.file) entries})
      declare -A generator restart
      ${lib.concatMapStrings (e: ''
        generator[${q e.file}]=${q e.generator}
        restart[${q e.file}]=${q (lib.concatStringsSep " " e.restart)}
      '') entries}

      # $1 is the rotated file, $2 its previous value
      post() {
        case $1 in
          ${lib.concatMapStrings (e: ''
            ${q e.file})
              local old=$2
              ${e.postRotate}
              ;;
          '') (lib.filter (e: e.postRotate != "") entries)}
          *) ;;
        esac
      }

      usage() {
        echo "usage: rotate-secrets [--all | FILE...]"
        echo "FILE is an absolute path or relative to /secrets. Without arguments the rotatable secrets are listed."
      }

      if [ $# -eq 0 ]; then
        for f in "''${files[@]}"; do
          if [ -e "$f" ]; then
            printf '%s  %s\n' "$(date -r "$f" '+%F %T')" "$f"
          else
            printf '%-19s  %s\n' missing "$f"
          fi
        done
        exit 0
      fi

      case $1 in
        -h | --help) usage; exit 0 ;;
      esac

      if [ "$(id -u)" -ne 0 ]; then
        echo "rotate-secrets must run as root" >&2
        exit 1
      fi

      selected=()
      if [ "$1" = --all ]; then
        selected=("''${files[@]}")
      else
        for arg in "$@"; do
          f=$arg
          [ -n "''${generator[$f]+x}" ] || f=/secrets/$arg
          if [ -z "''${generator[$f]+x}" ]; then
            echo "unknown secret: $arg" >&2
            usage >&2
            exit 1
          fi
          selected+=("$f")
        done
      fi

      # unique units, in the order they were first named; systemd orders
      # jobs queued by one command by their After= dependencies anyway
      gens=()
      units=()
      add() {
        local -n list=$1
        local u
        for u in "''${list[@]}"; do [ "$u" = "$2" ] && return; done
        list+=("$2")
      }
      for f in "''${selected[@]}"; do
        add gens "''${generator[$f]}"
        read -ra us <<<"''${restart[$f]}"
        for u in "''${us[@]}"; do add units "$u"; done
      done

      restore() {
        for f in "''${selected[@]}"; do
          if [ ! -s "$f" ] && [ -e "$f.old" ]; then
            mv "$f.old" "$f"
            echo "restored $f" >&2
          fi
        done
      }

      for f in "''${selected[@]}"; do
        rm -f "$f.old"
        if [ -e "$f" ]; then mv "$f" "$f.old"; fi
      done

      echo "regenerating: ''${gens[*]}"
      if ! systemctl restart "''${gens[@]}"; then
        restore
        exit 1
      fi
      for f in "''${selected[@]}"; do
        if [ ! -s "$f" ]; then
          echo "$f was not regenerated" >&2
          restore
          exit 1
        fi
      done

      if [ ''${#units[@]} -gt 0 ]; then
        echo "restarting: ''${units[*]}"
        systemctl restart "''${units[@]}"
      fi

      for f in "''${selected[@]}"; do
        if [ -e "$f.old" ]; then
          post "$f" "$f.old"
          rm -f "$f.old"
        fi
        echo "rotated $f"
      done
    '';
  };
in
{
  options.services.my.secrets.rotate = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          generator = lib.mkOption {
            type = lib.types.str;
            example = "oidc-secrets.service";
            description = "Oneshot unit that generates the file when it is missing.";
          };

          restart = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "Units to restart after the new value was generated.";
          };

          postRotate = lib.mkOption {
            type = lib.types.lines;
            default = "";
            description = "Shell run after the restarts, with $old the path of the previous value.";
          };
        };
      }
    );
    default = { };
    description = "Generated secret files that `rotate-secrets` can replace, keyed by path.";
  };

  options.services.my.secrets.package = lib.mkOption {
    type = lib.types.package;
    readOnly = true;
    default = rotateSecrets;
    description = "The rotate-secrets command.";
  };

  config = lib.mkIf (cfg.rotate != { }) {
    environment.systemPackages = [ rotateSecrets ];
  };
}
