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
