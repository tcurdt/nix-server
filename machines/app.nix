{
  config,
  # pkgs,
  # inputs,
  ...
}:
{

  networking.hostName = "app";
  system.stateVersion = "26.05";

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
    ../modules/acme-dns-client.nix

    ../modules/oidc-kanidm.nix
    ../modules/headscale.nix
    ../modules/headplane.nix

  ];

  services.my.caddy = {
    enable = true;

    # package = pkgs.caddy.withPlugins {
    #   plugins = [ "github.com/caddy-dns/acmedns@v0.7.0" ];
    #   hash = "sha256-ZI3OawB18O3q9P8Ub65AUjTunLdqn316LuXIYk5Qssk=";
    # };

    # globalConfig = ''
    #   acme_dns acmedns /secrets/acme-dns/caddy.json
    #   tls_resolvers 1.1.1.1 8.8.8.8
    # '';

    virtualHosts."files.vafer.org".extraConfig = ''
      root * /srv/files
      file_server
    '';
  };

  # services.acme-dns = {
  #   enable = true;
  #   settings = {
  #     general = {
  #       listen = "0.0.0.0:53";
  #       protocol = "both4";
  #       domain = "acme.vafer.org";
  #       nsname = "ns.vafer.org";
  #       nsadmin = "tcurdt.vafer.org";
  #       records = [
  #         "acme.vafer.org. NS ns.vafer.org."
  #       ];
  #     };
  #     api = {
  #       ip = "0.0.0.0";
  #       port = 8053;
  #       tls = "none";
  #       disable_registration = true;
  #     };
  #   };
  # };

  # networking.firewall.allowedTCPPorts = [ 53 ];
  # networking.firewall.allowedUDPPorts = [ 53 ];
  # networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 8053 ];

  # systemd.services.caddy = {
  #   wants = [ "acme-dns.service" ];
  #   after = [ "acme-dns.service" ];
  # };

  systemd.tmpfiles.rules = [
    "d /srv/files 0755 tcurdt root -"
    # "d /secrets/acme-dns 0750 root caddy -"
    # "z /secrets/acme-dns/caddy.json 0640 root caddy -"
  ];

  services.my.oidc = {
    server = "id.vafer.org";

    groups = {
      tailnet_users.displayName = "Tailnet Users";
      tailnet_admins.displayName = "Tailnet Admins";
    };

    # users are provisioned without credentials, enroll a passkey via a reset link:
    #   cat /secrets/kanidm/idm-admin-password
    #   kanidm login -D idm_admin
    #   kanidm person credential create-reset-token tcurdt -D idm_admin
    # then open the printed link and add a passkey. the same works for
    # adding another passkey or recovering a lost one.
    users = {
      tcurdt = {
        displayName = "Torsten Curdt";
        email = "tcurdt@vafer.org";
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
      callbackURLs = [ "${config.services.my.headplane.url}/admin/oidc/callback" ];
      launchURL = "${config.services.my.headplane.url}/admin";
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
    aliases."headplane.tail.vafer.org" = "app.tail.vafer.org";
  };

  services.my.acme-dns-client = {
    email = config.services.my.caddy.acme.email;
    # one wildcard for everything inside the tailnet, public DNS only needs
    #   _acme-challenge.tail.vafer.org. NS acme.tail.vafer.org.
    #   acme.tail.vafer.org.            A  <app public ip>
    certs."tail.vafer.org" = {
      domains = [ "*.tail.vafer.org" ];
      group = config.services.caddy.group;
      reload = [ "caddy.service" ];
    };
  };

  services.my.headplane = {
    server = "headplane.tail.vafer.org";
    certificateDir = config.services.my.acme-dns-client.certs."tail.vafer.org".directory;
    tailnetOnly = true;
    oidc.issuer = config.services.my.oidc.issuers.headplane;
  };

  services.my.tailscale = {
    enable = true;
    server = "head.vafer.org";
  };
}
