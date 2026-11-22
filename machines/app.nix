{
  config,
  # pkgs,
  # inputs,
  ...
}:
{

  networking.hostName = "app";
  system.stateVersion = "23.11";

  imports = [

    ../hardware/contabo-ext.nix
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

    ../modules/oidc-pocketid.nix
    ../modules/headscale.nix
    ../modules/headplane.nix

  ];

  services.my.caddy = {
    enable = true;
  };

  services.my.oidc = {
    server = "id.vafer.org";

    groups = {
      tailnet_users.displayName = "Tailnet Users";
      tailnet_admins.displayName = "Tailnet Admins";
    };

    users = {
      tcurdt = {
        displayName = "Torsten Curdt";
        email = "tcurdt@vafer.org";
        admin = true;
        groups = [
          "tailnet_users"
          "tailnet_admins"
        ];
      };
    };

    clients.headscale = {
      name = "Headscale";
      callbackURLs = [ "https://head.vafer.org/oidc/callback" ];
      secretFile = config.services.my.headscale.oidc.clientSecretPath;
      secretGroup = config.services.headscale.group;
      allowedGroups = [ "tailnet_users" ];
      services = [ "headscale" ];
    };

    clients.headplane = {
      name = "Headplane";
      callbackURLs = [ "https://head.vafer.org/admin/oidc/callback" ];
      launchURL = "https://head.vafer.org/admin";
      secretFile = config.services.my.headplane.oidc.clientSecretPath;
      secretGroup = config.services.headscale.group;
      allowedGroups = [ "tailnet_admins" ];
      services = [ "headplane" ];
    };
  };

  services.my.headscale = {
    server = "head.vafer.org";
    domain = "tail.vafer.org";
    oidc.issuer = config.services.my.oidc.issuers.headscale;
  };

  services.my.headplane = {
    server = "head.vafer.org";
    oidc.issuer = config.services.my.oidc.issuers.headplane;
  };

  services.my.tailscale = {
    enable = true;
    server = "head.vafer.org";
  };
}
