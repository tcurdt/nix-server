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

# add a machine to the garage cluster of the seed: copy the rpc secret, connect the nodes and assign it in the layout
garage-join machine:
    #!/usr/bin/env bash
    set -euo pipefail
    out=$(nix eval --raw .#nixosConfigurations --apply 'cs:
      let
        names = builtins.attrNames cs;
        garage = n: cs.${n}.config.services.my.garage or { };
        m = garage "{{ machine }}";
        seeds = builtins.filter (n: (garage n).enable or false && (garage n).seed) names;
        ts = cs."{{ machine }}".config.services.my.tailscale or { };
        controls = builtins.filter
          (n: (cs.${n}.config.services.my.headscale.server or null) == ts.server)
          names;
      in
        if !(cs ? "{{ machine }}") then throw "{{ machine }}: no such machine in this flake"
        else if !(m.enable or false) then throw "{{ machine }}: services.my.garage is not enabled"
        else if m.seed then throw "{{ machine }}: is the seed, nothing to join"
        else if builtins.length seeds != 1 then throw "need exactly one machine with services.my.garage.seed, found: ${toString seeds}"
        else if ts.server or null == null || controls == [ ] then throw "{{ machine }}: no headscale in this flake for its tailnet"
        else
          let
            seed = builtins.head seeds;
            s = garage seed;
          in
            if s.replicationFactor != m.replicationFactor then throw "replicationFactor differs: ${seed} has ${toString s.replicationFactor}, {{ machine }} ${toString m.replicationFactor}"
            else builtins.concatStringsSep " " [
              seed s.rpcSecretFile m.rpcSecretFile m.metadataDir (toString m.rpcPort)
              m.zone (toString m.capacity) (toString m.replicationFactor)
              cs.${builtins.head controls}.config.services.my.headscale.domain
            ]')
    read -r seed seedSecret secret meta port zone capacity rf domain <<< "$out"
    echo "joining {{ machine }} to the garage cluster of $seed"
    if [ "$rf" = 1 ]; then
      echo "warning: replicationFactor is 1, objects get spread over the nodes, not copied" >&2
    fi

    # the rpc secret is the same on all nodes, garage on {{ machine }} waits for it
    want=$(ssh "$seed" sudo sha256sum "$seedSecret" | cut -d' ' -f1)
    have=$(ssh {{ machine }} "sudo sha256sum $secret 2>/dev/null" | cut -d' ' -f1 || true)
    if [ -z "$have" ]; then
      echo "copying the rpc secret"
      ssh "$seed" sudo cat "$seedSecret" | ssh {{ machine }} "sudo install -D -m 0600 /dev/stdin $secret"
      ssh {{ machine }} sudo systemctl restart garage.service
    elif [ "$have" != "$want" ]; then
      echo "{{ machine }} has a different rpc secret, is it part of another cluster?" >&2
      exit 1
    fi

    id=""
    for _ in $(seq 30); do
      id=$(ssh {{ machine }} sudo garage node id -q 2>/dev/null | cut -d@ -f1) && [ -n "$id" ] && break
      sleep 1
    done
    if [ -z "$id" ]; then
      echo "garage on {{ machine }} does not answer" >&2
      exit 1
    fi

    echo "connecting $seed to $id@{{ machine }}.$domain:$port"
    ssh "$seed" sudo garage node connect "$id@{{ machine }}.$domain:$port"

    layout=$(ssh "$seed" sudo garage json-api GetClusterLayout)
    if jq -e --arg id "$id" 'any(.roles[]; .id == $id)' <<< "$layout" >/dev/null; then
      echo "{{ machine }} already has a role in the layout"
    else
      ssh "$seed" sudo garage layout assign -z "$zone" -c "$capacity" "$id" >/dev/null
      ssh "$seed" sudo garage layout show
      read -r -p "apply this layout? data gets moved between the nodes [y/N] " ok
      if [ "$ok" != y ]; then
        ssh "$seed" sudo garage layout revert --yes >/dev/null
        exit 1
      fi
      ssh "$seed" sudo garage layout apply --version "$(( $(jq .version <<< "$layout") + 1 ))"
    fi

    ssh {{ machine }} sudo systemctl restart garage-provision.service

    # peers are remembered across restarts once the discovery loop saved them, at most a minute
    echo "waiting for {{ machine }} to save its peer list"
    for _ in $(seq 15); do
      size=$(ssh {{ machine }} "sudo stat -c %s $meta/peer_list 2>/dev/null" || echo 0)
      [ "$size" -gt 1 ] && break
      sleep 5
    done
    ssh {{ machine }} sudo garage status
