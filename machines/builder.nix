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

    ../modules/caddy.nix
    ../modules/tailscale.nix

    ../modules/forgejo.nix
  ];

  services.my.caddy = {
    enable = true;
  };

  # just join builder
  services.my.tailscale = {
    enable = true;
    server = "head.vafer.org";
  };

  services.my.forgejo = {
    server = "git.vafer.org";
    oidc.issuer = "id.vafer.org";
  };

  #   services.my.cache-nix = {
  #     enable = true;
  #     server = "nix.vafer.org";
  #   };

  #   services.my.cache-oci = {
  #     enable = true;
  #   };

}
