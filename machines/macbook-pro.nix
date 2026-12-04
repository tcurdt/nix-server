{ pkgs, ... }:
{

  networking.hostName = "shodan";
  networking.computerName = "shodan";
  system.stateVersion = 5;

  nixpkgs.hostPlatform = "aarch64-darwin";

  imports = [
    ../modules/users.nix
    ../users/tcurdt.nix
  ];

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    trusted-users = [ "@admin" ];
  };
  nix.gc.automatic = true;
  nix.optimise.automatic = true;

  security.pam.services.sudo_local.touchIdAuth = true;

  users.users.tcurdt.profile = {
    packages = [ pkgs.nixd ]; # language server for zed
    sessionVariables.JAVA_HOME = "/opt/homebrew/opt/openjdk";
    sessionPath = [ ".cargo/bin" ];
  };

}
