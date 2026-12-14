{
  config,
  lib,
  pkgs,
  # inputs,
  ...
}:
let
  # kanidm group members are authoritative from here (provision overwrites them)
  membersOf =
    group:
    lib.attrNames (lib.filterAttrs (_: u: lib.elem group u.groups) config.services.my.oidc.users);
in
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
    ../modules/forgejo.nix
    # ../modules/garage.nix
    # ../modules/openobserve.nix

  ];

  services.my.caddy = {
    enable = true;

    # new passphrase for files.vafer.org/secret: sudo rotate-caddy-files-secret
    basicAuth.files = {
      user = "files";
      file = "/secrets/caddy/files/secret";
    };

    virtualHosts."files.vafer.org".extraConfig =
      let
        auth = config.services.my.caddy.basicAuth.files;
      in
      ''
        root * /srv/files

        @secret path /secret /secret/*
        basic_auth @secret {
          ${auth.user} {file.${auth.file}}
        }

        file_server
      '';
  };

  systemd.tmpfiles.rules = [
    "d /srv/files 0755 tcurdt root -"
  ];

  # ad-hoc log receiver: socat - TCP-LISTEN:22222,fork,reuseaddr | tee -a remote.log
  networking.firewall.allowedTCPPorts = [ 22222 ];
  environment.systemPackages = [ pkgs.socat ];

  services.my.oidc = {
    server = "id.vafer.org";

    groups = {
      tailnet_users.displayName = "Tailnet Users";
      tailnet_admins.displayName = "Tailnet Admins";
      git_users.displayName = "Git Users";
      git_admins.displayName = "Git Admins";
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
          "git_users"
          "git_admins"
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

    clients.forgejo = {
      name = "Forgejo";
      callbackURLs = [ config.services.my.forgejo.oidc.callbackURL ];
      launchURL = config.services.my.forgejo.url;
      secretFile = config.services.my.forgejo.oidc.clientSecretPath;
      secretGroup = config.services.forgejo.group;
      allowedGroups = [
        "git_users"
        "git_admins"
      ];
      services = [ "forgejo" ];
    };
  };

  services.my.headscale = {
    server = "head.vafer.org";
    domain = "tail.vafer.org";
    oidc.issuer = config.services.my.oidc.issuers.headscale;
    aliases."headplane.tail.vafer.org" = "app.tail.vafer.org";
    aliases."git.tail.vafer.org" = "app.tail.vafer.org";
    # aliases."otel.tail.vafer.org" = "app.tail.vafer.org";
  };

  services.my.acme-dns-client = {
    email = config.services.my.caddy.acme.email;

    # one wildcard cert for everything inside the tailnet:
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

  # git over ssh: forgejo@git.tail.vafer.org:<owner>/<repo>.git
  services.my.forgejo = {
    server = "git.tail.vafer.org";
    package = pkgs.forgejo;
    certificateDir = config.services.my.acme-dns-client.certs."tail.vafer.org".directory;
    tailnetOnly = true;
    oidc = {
      issuer = config.services.my.oidc.issuers.forgejo;
      name = "kanidm";
      # groups claim carries SPNs
      adminGroup = "git_admins@${config.services.my.oidc.domain}";
      # synced on deploy
      allowedUsers = lib.unique (membersOf "git_users" ++ membersOf "git_admins");
      adminUsers = membersOf "git_admins";
    };
    runners.builder = { };
    runners.home-ber = { };
  };

  #   # single node for now, see modules/garage.nix for adding home-ber
  #   services.my.garage = {
  #     enable = true;
  #     seed = true;
  #     buckets = [ "openobserve" ];
  #     keys.openobserve = {
  #       inherit (config.services.my.openobserve.s3) accessKeyFile secretKeyFile;
  #       buckets = [ "openobserve" ];
  #     };
  #   };
  #
  #   # otlp: http://otel.tail.vafer.org:5080/api/default, grpc otel.tail.vafer.org:5081
  #   # (or https://otel.tail.vafer.org/api/default through caddy)
  #   # login: root@otel.tail.vafer.org, sudo cat /secrets/openobserve/root-password
  #   services.my.openobserve = {
  #     enable = true;
  #     server = "otel.tail.vafer.org";
  #     certificateDir = config.services.my.acme-dns-client.certs."tail.vafer.org".directory;
  #     tailnetOnly = true;
  #     s3 = {
  #       endpoint = config.services.my.garage.endpoint;
  #       inherit (config.services.my.garage) region;
  #     };
  #   };

  services.my.tailscale = {
    enable = true;
    server = "head.vafer.org";
  };
}
