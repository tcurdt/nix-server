{
  config,
  # pkgs,
  ...
}:
let
  oidc = config.services.my.oidc;
in
{

  networking.hostName = "home-ber";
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

    ../modules/caddy.nix
    ../modules/tailscale.nix

    ../modules/oidc-kanidm.nix
    ../modules/forgejo.nix
    ../modules/forgejo-runner.nix
    ../modules/grafana.nix
    ../modules/paperless.nix
  ];

  services.my.caddy = {
    enable = true;
  };

  # just join home-ber
  services.my.tailscale = {
    enable = true;
    server = "head.vafer.org";
  };

  # just runner home-ber
  services.my.forgejo-runner = {
    enable = true;
    connections.app.url = "https://git.tail.vafer.org/";
    # container jobs don't trust the home CA, so only host jobs here
    connections.home = {
      url = config.services.my.forgejo.url;
      labels = [
        "nix:host"
        "native:host"
      ];
    };
  };

  services.my.oidc = {
    server = "id.home";
    domain_crt = "/secrets/certs/id.home/server.crt";
    domain_key = "/secrets/certs/id.home/server.key";

    groups = {
      forgejo_users.displayName = "Forgejo Users";
      forgejo_admins.displayName = "Forgejo Admins";
      grafana_users.displayName = "Grafana Users";
      grafana_admins.displayName = "Grafana Admins";
      paperless_users.displayName = "Paperless Users";
      paperless_admins.displayName = "Paperless Admins";
    };

    # users are provisioned without credentials, enroll a passkey via a reset link:
    #   cat /secrets/kanidm/idm-admin-password
    #   kanidm login -D idm_admin
    #   kanidm person credential create-reset-token tcurdt -D idm_admin
    # then open the printed link and add a passkey.
    users = {
      tcurdt = {
        displayName = "Torsten Curdt";
        email = "tcurdt@vafer.org";
        groups = [
          "forgejo_users"
          "forgejo_admins"
          "grafana_users"
          "grafana_admins"
          "paperless_users"
          "paperless_admins"
        ];
      };
    };

    clients.forgejo = {
      name = "Forgejo";
      callbackURLs = [ config.services.my.forgejo.oidc.callbackURL ];
      launchURL = config.services.my.forgejo.url;
      secretFile = config.services.my.forgejo.oidc.clientSecretPath;
      secretGroup = config.services.forgejo.group;
      allowedGroups = [
        "forgejo_users"
        "forgejo_admins"
      ];
      services = [ "forgejo" ];
    };

    clients.grafana = {
      name = "Grafana";
      callbackURLs = [ "${config.services.my.grafana.url}login/generic_oauth" ];
      launchURL = config.services.my.grafana.url;
      secretFile = config.services.my.grafana.oidc.clientSecretPath;
      secretGroup = "grafana";
      allowedGroups = [
        "grafana_users"
        "grafana_admins"
      ];
      services = [ "grafana" ];
    };

    clients.paperless = {
      name = "Paperless";
      callbackURLs = [
        "${config.services.my.paperless.url}/accounts/oidc/${config.services.my.paperless.oidc.providerId}/login/callback/"
      ];
      launchURL = config.services.my.paperless.url;
      secretFile = config.services.my.paperless.oidc.clientSecretPath;
      allowedGroups = [
        "paperless_users"
        "paperless_admins"
      ];
      # read by root when rendering the paperless env file
      services = [
        "paperless-oidc-env"
        "paperless-web"
      ];
    };
  };

  services.my.paperless = {
    server = "paperless.home";
    domain_crt = "/secrets/certs/paperless.home/server.crt";
    domain_key = "/secrets/certs/paperless.home/server.key";
    # the home CA has no keyUsage extension, which python rejects in strict mode
    strictX509 = false;
    oidc = {
      issuer = oidc.issuers.paperless;
      name = "Kanidm";
      providerId = "kanidm";
      # groups claim carries SPNs
      adminGroup = "paperless_admins@${oidc.domain}";
    };
  };

  services.my.forgejo = {
    server = "git.home";
    domain_crt = "/secrets/certs/git.home/server.crt";
    domain_key = "/secrets/certs/git.home/server.key";
    oidc = {
      issuer = oidc.issuers.forgejo;
      name = "kanidm";
      adminGroup = "forgejo_admins@${oidc.domain}";
    };
    runners.home-ber = { };
  };

  services.my.grafana = {
    enable = true;
    server = "grafana.home";
    domain_crt = "/secrets/certs/grafana.home/server.crt";
    domain_key = "/secrets/certs/grafana.home/server.key";
    oidc = {
      issuer = oidc.issuers.grafana;
      provider = "kanidm";
      adminGroup = "grafana_admins@${oidc.domain}";
    };
    # dashboards = [
    # ];
    # datasources = [
    # ];
  };

}
