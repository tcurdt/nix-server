{
  inputs = {

    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    user.url = "github:tcurdt/nix-user";

    darwin.url = "github:nix-darwin/nix-darwin";
    darwin.inputs.nixpkgs.follows = "nixpkgs";

    # comin.url = "github:nlewo/comin";
    # comin.inputs.nixpkgs.follows = "nixpkgs";

    # formcha.url = "github:tcurdt/formcha";
    # formcha.inputs.nixpkgs.follows = "nixpkgs";

    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    acme-dns-client.url = "github:tcurdt/acme-dns-client";
    acme-dns-client.inputs.nixpkgs.follows = "nixpkgs";

  };

  outputs =
    {
      nixpkgs,
      # comin,
      # formcha,
      disko,
      darwin,
      ...
    }@inputs:
    {

      darwinConfigurations = {

        shodan = darwin.lib.darwinSystem {
          specialArgs = { inherit inputs; };
          modules = [
            ./machines/macbook-pro.nix
          ];
        };

      };

      nixosConfigurations = {

        app = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs; };
          modules = [
            ./machines/app.nix
          ];
        };

        builder = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs; };
          modules = [
            ./machines/builder.nix
          ];
        };

        # michael = nixpkgs.lib.nixosSystem {
        #   system = "x86_64-linux";
        #   specialArgs = { inherit inputs; };
        #   modules = [
        #     inputs.disko.nixosModules.disko
        #     ./machines/michael.nix
        #   ];
        # };

        # k3s-server = nixpkgs.lib.nixosSystem {
        #   system = "x86_64-linux";
        #   specialArgs = { inherit inputs; };
        #   modules = [
        #     inputs.disko.nixosModules.disko
        #     ./machines/k3s-server.nix
        #     # { networking.hostName = "blue-c-1"; }
        #   ];
        # };

        # k3s-runner = nixpkgs.lib.nixosSystem {
        #   system = "x86_64-linux";
        #   specialArgs = { inherit inputs; };
        #   modules = [
        #     inputs.disko.nixosModules.disko
        #     ./machines/k3s-runner.nix
        #   ];
        # };

        macbook-air = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs; };
          modules = [
            ./machines/macbook-air.nix
          ];
        };

        # home-goe = nixpkgs.lib.nixosSystem {
        #   specialArgs = { inherit inputs; };
        #   modules = [
        #     ./machines/home-goe.nix
        #     ./modules/comin.nix
        #   ];
        # };

        home-ber = nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs; };
          modules = [
            ./machines/home-ber.nix
            # ./modules/comin.nix
          ];
        };

      };
    };
}
