{
  inputs,
  lib,
  options,
  ...
}:
let
  isDarwin = options ? launchd;
in
{
  # one module for both platforms; the flake exports it under both names
  imports = [ inputs.user.nixosModules.profiles ];

  config = lib.mkMerge [
    {
      programs.bash.enable = true;
    }

    (lib.optionalAttrs (!isDarwin) {
      security.sudo.wheelNeedsPassword = false;
      security.sudo.execWheelOnly = true;

      users.mutableUsers = false;
    })
  ];
}
