# install

    nix run github:nix-community/nixos-anywhere -- \
      --flake github:tcurdt/nix-server#app \
      --build-on remote

# maintain

    just update

    just build app
    just diff app
    just switch app

    just build home-ber
    just diff home-ber
    just switch home-ber

    just build macbook-air
    just diff macbook-air
    just switch macbook-air
