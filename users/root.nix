{
  inputs,
  pkgs,
  lib,
  config,
  ...
}:
{
  users.users.root = {
    profile = import inputs.user.lib.profiles.tcurdt;
    shell = pkgs.bash;

    openssh.authorizedKeys.keyFiles = [
      ../keys/tcurdt.pub
      ../keys/tcurdt-ed25519.pub
    ];
    hashedPassword = lib.mkIf (config.users.users.root.hashedPasswordFile == null) (lib.mkDefault "*");
  };
}
