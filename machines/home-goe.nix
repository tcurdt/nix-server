{
  # pkgs,
  ...
}:
{

  networking.hostName = "home-goe";
  networking.domain = "home";
  system.stateVersion = "23.11";

  security.pki.certificateFiles = [ ../ca/home.crt ];

  imports = [

    ../hardware/lenovo-ext.nix

    ../modules/server.nix

    ../modules/users.nix
    ../users/root.nix
    ../users/tcurdt.nix
    {
      users.users.root.hashedPasswordFile = "/secrets/users/root.hash";
    }

  ];
}
