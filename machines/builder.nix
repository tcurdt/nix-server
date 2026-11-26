{
  # config,
  # pkgs,
  # inputs,
  ...
}:
{

  networking.hostName = "builder";
  system.stateVersion = "26.05";

  imports = [

    ../hardware/hetzner-ext-bios.nix
    ../modules/server.nix

    ../modules/users.nix
    ../users/root.nix
    ../users/tcurdt.nix
    {
      # create: nix run nixpkgs#mkpasswd -- -m sha-512
      # verify: su - root
      users.users.root.hashedPassword = "$6$Eozf9e/DlpROw8Jb$sfOqOMwgH9fp5hOtUysCTRNdcA1/twTZ8BzosZ3hp8.BGFZG3Ga2z3G3Yq6PWI8F3fpEzpDkNJ.g7ceysygS00";
    }

    ../modules/tailscale.nix
    ../modules/forgejo-runner.nix
  ];

  # just join builder
  services.my.tailscale = {
    enable = true;
    server = "head.vafer.org";
  };

  # registered on app via: just runner builder
  # runs-on: nix (on this host, with nix) or ubuntu-latest (podman container)
  services.my.forgejo-runner = {
    enable = true;
    connections.app.url = "https://git.tail.vafer.org/";
  };

  #   services.my.cache-nix = {
  #     enable = true;
  #     server = "nix.vafer.org";
  #   };

  #   services.my.cache-oci = {
  #     enable = true;
  #   };

}
