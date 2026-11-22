{
  # pkgs,
  ...
}:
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

    ../modules/oidc-pocketid.nix
    ../modules/forgejo.nix
    ../modules/grafana.nix
    ../modules/paperless.nix
  ];

  services.my.caddy = {
    enable = true;
  };

  services.my.paperless = {
    server = "paperless.home";
    domain_crt = "/secrets/certs/paperless.home/server.crt";
    domain_key = "/secrets/certs/paperless.home/server.key";
    # the home CA has no keyUsage extension, which python rejects in strict mode
    strictX509 = false;
    oidc = {
      issuer = "id.home";
      adminGroup = "paperless_admins";
    };
  };

  # openssl rand -hex 32 | tr -d "\n" > /secrets/pocket-id/secret.key
  # open https://id.home/setup
  services.my.oidc = {
    server = "id.home";
    domain_crt = "/secrets/certs/id.home/server.crt";
    domain_key = "/secrets/certs/id.home/server.key";

    # groups = [
    #   "Forgejo Admins"
    #   "Grafana Admins"
    #   "Paperless Admins"
    # ];

    # clients = [
    #   {
    #     client_id = "forgejo";
    #     pkce = true;
    #     consent = false;
    #     callbacks = [
    #       "https://git.home/user/oauth2/pocket-id/callback"
    #     ];
    #     secret = "/secrets/forgejo/oidc-client-secret";
    #   }
    #   {
    #     client_id = "grafana";
    #     pkce = true;
    #     consent = false;
    #     callbacks = [
    #       "https://grafana.home/login/generic_oauth"
    #     ];
    #     secret = "/secrets/grafana/oidc-client-secret";
    #   }
    #   {
    #     client_id = "paperless";
    #     pkce = true;
    #     consent = false;
    #     callbacks = [
    #       "https://paperless.home/accounts/oidc/pocket-id/login/callback/"
    #     ];
    #     secret = "/secrets/paperless/oidc-client-secret";
    #   }
    # ];
  };

  services.my.forgejo = {
    server = "git.home";
    domain_crt = "/secrets/certs/git.home/server.crt";
    domain_key = "/secrets/certs/git.home/server.key";
    oidc = {
      issuer = "id.home";
      adminGroup = "forgejo_admins";
    };
  };

  services.my.grafana = {
    enable = true;
    server = "grafana.home";
    domain_crt = "/secrets/certs/grafana.home/server.crt";
    domain_key = "/secrets/certs/grafana.home/server.key";
    oidc = {
      issuer = "id.home";
      adminGroup = "grafana_admins";
    };
    # dashboards = [
    # ];
    # datasources = [
    # ];
  };

}
