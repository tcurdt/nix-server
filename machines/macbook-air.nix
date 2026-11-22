{
  config,
  lib,
  ...
}:
{

  networking.hostName = "macbook-air";
  networking.domain = "home";
  system.stateVersion = "26.05";

  security.pki.certificateFiles = [ ../ca/home.crt ];

  imports = [

    ../hardware/macbook-air.nix

    ../modules/desktop.nix

    ../modules/users.nix
    ../users/root.nix
    ../users/tcurdt.nix
    {
      users.users.root.hashedPasswordFile = "/secrets/users/root.hash";
      users.users.tcurdt.hashedPasswordFile = "/secrets/users/tcurdt.hash";
    }

    ../modules/tailscale.nix
  ];

  # sudo tailscale up --login-server https://head.vafer.org
  services.my.tailscale = {
    enable = true;
    server = "head.vafer.org";
    authKeyFile = null; # OIDC
    tags = [ ];
  };

  # single-user laptop: the disk passphrase at boot is the login.
  # runs once per boot; logging out shows the normal login screen.
  services.greetd.settings.initial_session = {
    user = "tcurdt";
    command = lib.getExe' config.programs.umbriel.package "start-umbriel";
  };

  # desktop config files, linked into ~/.config. The "${...}" copies each
  # file into the store with the system; a bare path would only be a
  # string and the link would point nowhere on the machine.
  users.users.tcurdt.profile.files = {
    ".config/umbriel/config.toml" = "${../desktop/umbriel/config.toml}";
    ".config/noctalia/config.toml" = "${../desktop/noctalia/config.toml}";
  };

}
