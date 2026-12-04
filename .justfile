set quiet

check:
    nix flake check --all-systems path:.

update:
    nix flake update

# build and activate the nix-darwin config matching this Mac's hostname
darwin:
    sudo darwin-rebuild switch --flake path:.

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
    printf '%s' "$key" | ssh {{ machine }} "sudo mkdir -p $(dirname "$keyfile") && sudo sh -c 'umask 077; cat > $keyfile' && sudo systemctl restart tailscaled-autoconnect"

# copy each of a runner's tokens to the forgejo machine it connects to and register it there
runner machine:
    #!/usr/bin/env bash
    set -euo pipefail
    out=$(nix eval --raw .#nixosConfigurations --apply 'cs:
      let
        r = cs."{{ machine }}".config.services.my.forgejo-runner or { };
        norm = u: if builtins.match ".*/" u != null then u else "${u}/";
        serverFor = conn: c:
          let
            servers = builtins.filter
              (n: let f = cs.${n}.config.services.my.forgejo or { }; in
                (f.server or "") != "" && norm f.url == norm c.url && (f.runners or { }) ? ${r.name})
              (builtins.attrNames cs);
          in
            if servers == [ ] then throw "{{ machine }}: connection ${conn}: no machine serves ${c.url} with services.my.forgejo.runners.${r.name}"
            else let s = builtins.head servers; in
              "${s} ${conn} ${c.tokenFile} ${cs.${s}.config.services.my.forgejo.runners.${r.name}.tokenFile}\n";
      in
        if !(cs ? "{{ machine }}") then throw "{{ machine }}: no such machine in this flake"
        else if !(r.enable or false) then throw "{{ machine }}: services.my.forgejo-runner is not enabled"
        else builtins.concatStringsSep "" (builtins.attrValues (builtins.mapAttrs serverFor r.connections))')
    while read -r server conn tokenfile copy; do
      echo "registering {{ machine }} ($conn) on $server"
      ssh -n {{ machine }} sudo cat "$tokenfile" \
        | ssh "$server" "sudo install -D -m 0640 -o root -g forgejo /dev/stdin $copy && sudo systemctl restart forgejo-runners && sudo journalctl -u forgejo-runners -n 5 --no-pager -o cat"
    done <<< "$out"
    unit=$(nix eval --raw .#nixosConfigurations.{{ machine }}.config.services.my.forgejo-runner.unit)
    # the unit name contains a backslash (home\x2dber), quote it for the remote shell
    ssh {{ machine }} "sudo systemctl restart $(printf '%q' "$unit")"
