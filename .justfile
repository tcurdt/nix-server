set quiet

check:
    nix flake check --all-systems path:.

update:
    nix flake update

build machine:
    nix build --eval-store daemon --store ssh-ng://{{ machine }} --no-link .#nixosConfigurations.{{ machine }}.config.system.build.toplevel

diff machine:
    ssh {{ machine }} nvd diff /run/current-system $(nix eval --raw .#nixosConfigurations.{{ machine }}.config.system.build.toplevel.outPath)

test machine:
    nix run --inputs-from . nixpkgs#nixos-rebuild -- test --no-reexec --flake .#{{ machine }} --build-host {{ machine }} --target-host {{ machine }}

switch machine:
    nix run --inputs-from . nixpkgs#nixos-rebuild -- switch --no-reexec --flake .#{{ machine }} --build-host {{ machine }} --target-host {{ machine }}

join machine:
    #!/usr/bin/env bash
    set -euo pipefail
    out=$(nix eval --raw .#nixosConfigurations --apply 'cs:
      let
        ts = cs."{{ machine }}".config.services.my.tailscale or { };
        controls = builtins.filter
          (n: (cs.${n}.config.services.my.headscale.server or null) == ts.server)
          (builtins.attrNames cs);
      in
        if !(cs ? "{{ machine }}") then throw "{{ machine }}: no such machine in this flake"
        else if !(ts.enable or false) then throw "{{ machine }}: services.my.tailscale is not enabled"
        else if ts.server == null || controls == [ ] then throw "{{ machine }}: no headscale for ${toString ts.server} in this flake"
        else if ts.authKeyFile == null then throw "{{ machine }}: services.my.tailscale.authKeyFile is null"
        else if ts.tags == [ ] then throw "{{ machine }}: services.my.tailscale.tags is empty"
        else "${builtins.head controls} ${builtins.concatStringsSep "," ts.tags} ${toString ts.authKeyFile}"')
    read -r control tags keyfile <<< "$out"
    echo "joining {{ machine }} via $control as $tags"
    key=$(ssh "$control" sudo headscale preauthkeys create --tags "$tags" --expiration 5m)
    printf '%s' "$key" | ssh {{ machine }} "sudo install -d -m 700 $(dirname "$keyfile") && sudo sh -c 'umask 077; cat > $keyfile' && sudo systemctl restart tailscaled-autoconnect"

# copy a runner's token to the forgejo machine that lists it and register it there
runner machine:
    #!/usr/bin/env bash
    set -euo pipefail
    out=$(nix eval --raw .#nixosConfigurations --apply 'cs:
      let
        r = cs."{{ machine }}".config.services.my.forgejo-runner or { };
        servers = builtins.filter
          (n: (cs.${n}.config.services.my.forgejo.runners or { }) ? ${r.name})
          (builtins.attrNames cs);
      in
        if !(cs ? "{{ machine }}") then throw "{{ machine }}: no such machine in this flake"
        else if !(r.enable or false) then throw "{{ machine }}: services.my.forgejo-runner is not enabled"
        else if servers == [ ] then throw "{{ machine }}: no services.my.forgejo.runners.${r.name} in this flake"
        else
          let server = builtins.head servers; in
          "${server} ${r.name} ${r.tokenFile} ${cs.${server}.config.services.my.forgejo.runners.${r.name}.tokenFile}"')
    read -r server name tokenfile copy <<< "$out"
    echo "registering runner $name from {{ machine }} on $server"
    ssh {{ machine }} sudo cat "$tokenfile" \
      | ssh "$server" "sudo install -D -m 0640 -o root -g forgejo /dev/stdin $copy && sudo systemctl restart forgejo-runners && sudo journalctl -u forgejo-runners -n 5 --no-pager -o cat"
    ssh {{ machine }} sudo systemctl restart "forgejo-runner-$name"
