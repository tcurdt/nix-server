{
  # config,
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
    # ../modules/oidc.nix
    # ../modules/headscale.nix

    # ../modules/tailscale.nix

    # ../modules/podman.nix
    # ../modules/mmdb.nix
    # ../modules/nginx.nix
    # ../modules/forgejo.nix
    # ../modules/ntfy.nix
    # ../modules/grafana.nix
    # ../modules/cache-nix.nix
    # ../modules/cache-oci.nix
    # ../modules/db-postgres.nix
  ];

  services.my.caddy = {
    enable = true;
  };

  # environment.systemPackages = [
  #   pkgs.secretspec
  #   pkgs.sops
  #   pkgs.age
  # ];

  # systemd.tmpfiles.rules = [
  #   "d /etc/secretspec/keys 0700 root root -"
  # ];

  #   environment.etc."secretspec/secretspec.toml".source =
  #     (pkgs.formats.toml { }).generate "secretspec.toml"
  #       {
  #         project = {
  #           name = "app";
  #           revision = "1.0";
  #         };
  #         providers.sops = "sops:///etc/secretspec/secrets.enc.yaml?age_key_file=/etc/secretspec/keys/age.txt&sops_config=/etc/secretspec/.sops.yaml";
  #
  #         profiles.default = {
  #           # POSTGRES_PASSWORD = {
  #           #   description = "postgres password";
  #           #   type = "password";
  #           #   generate = true;
  #           # };
  #           SEED = {
  #             description = "application seed";
  #             required = true;
  #             providers = [ "sops" ];
  #           };
  #         };
  #       };

  #   services.my.headscale = {
  #     server = "head.vafer.org";
  #     domain = "tail.vafer.org";
  #     oidc = {
  #       issuer = "id.vafer.org";
  #     };
  #   };
  #
  #   services.my.oidc = {
  #     server = "id.vafer.org";
  #   };

  #   services.my.podman = {
  #     enable = true;
  #     networks.app = { };
  #   };
  #
  #   # both containers join the "app" network and reach each other by name,
  #   # e.g. web -> http://api:80
  #   virtualisation.oci-containers.containers = {
  #
  #     web = {
  #       image = "docker.io/traefik/whoami:v1.9.0";
  #       ports = [ "127.0.0.1:8080:80" ];
  #       networks = [ "app" ];
  #     };
  #
  #     api = {
  #       image = "docker.io/traefik/whoami:v1.9.0";
  #       networks = [ "app" ];
  #     };
  #
  #   };
  #   services.my.mmdb = {
  #     enable = true;
  #   };
  #
  #   services.my.tailscale = {
  #     enable = true;
  #     server = "head.vafer.org";
  #   };
  #   services.my.ntfy = {
  #     enable = true;
  #     server = "ntfy.vafer.org";
  #   };
  #   services.my.forgejo = {
  #     server = "git.vafer.org";
  #     oidc = {
  #       issuer = "id.vafer.org";
  #     };
  #   };
  #   services.my.grafana = {
  #     enable = true;
  #     oidc = {
  #       issuer = "id.vafer.org";
  #     };
  #   };
  #   services.my.cache-nix = {
  #     enable = true;
  #     server = "nix.vafer.org";
  #   };
  #   services.my.cache-oci = {
  #     enable = true;
  #   };
  #   services.my.postgres = {
  #     enable = true;
  #
  #     package = pkgs.postgresql_18;
  #
  #     # listenAddress = "0.0.0.0";
  #     # port = 5432;
  #
  #     # psql -h /run/postgres/main -U postgres
  #     unixSocketDir = "/run/postgres/main";
  #
  #     databases = [
  #       # "foo"
  #       # "bar"
  #     ];
  #
  #     settings = {
  #       shared_buffers = "256MB";
  #       effective_cache_size = "1GB";
  #       work_mem = "4MB";
  #       shared_preload_libraries = "pg_stat_statements";
  #       log_connections = true; # log connections
  #       log_min_duration_statement = 500; # log slow queries
  #       log_statement = "ddl"; # log schema changes
  #       log_duration = false; # keep it in a single log line
  #       log_line_prefix = "%t [%u@%d] "; # timestamp, user, db
  #     };
  #   };

  # environment.systemPackages = [
  #   pkgs.postgresql_18 # psql
  # ];

}
