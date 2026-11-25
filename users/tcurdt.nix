{
  inputs,
  pkgs,
  lib,
  config,
  ...
}:
{
  users.users.tcurdt = {
    profile = import inputs.user.profile.tcurdt;
    shell = pkgs.bash;

    openssh.authorizedKeys.keyFiles = [ ../keys/tcurdt.pub ];
    hashedPassword = lib.mkIf (config.users.users.tcurdt.hashedPasswordFile == null) (
      lib.mkDefault "*"
    );

    isNormalUser = true;
    extraGroups = [
      "wheel"
      "docker"
      "networkmanager"
    ];

  };
}
