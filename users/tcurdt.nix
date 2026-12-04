{
  inputs,
  pkgs,
  lib,
  config,
  options,
  ...
}:
let
  isDarwin = options ? launchd;
in
{
  config.users.users.tcurdt = lib.mkMerge [
    {
      profile = import inputs.user.lib.profiles.tcurdt;

      openssh.authorizedKeys.keyFiles = [
        ../keys/tcurdt.pub
        ../keys/tcurdt-ed25519.pub
      ];
    }

    # macOS owns the account; nix-darwin only needs to know where home is.
    # The login shell stays the macOS default (zsh).
    (lib.optionalAttrs isDarwin {
      home = "/Users/tcurdt";
    })

    (lib.optionalAttrs (!isDarwin) {
      shell = pkgs.bash;

      hashedPassword = lib.mkIf (config.users.users.tcurdt.hashedPasswordFile == null) (
        lib.mkDefault "*"
      );

      isNormalUser = true;
      extraGroups = [
        "wheel"
        "docker"
        "networkmanager"
      ];
    })
  ];
}
