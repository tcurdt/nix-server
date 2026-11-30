# Desktop/laptop base with Umbriel and Noctalia. Use instead of server.nix,
# not together.
#
# Login is via greetd/tuigreet, which runs start-umbriel. Umbriel is the
# compositor; it autostarts the Noctalia shell, which provides the bar,
# launcher, notifications, lock screen, idle handling and screenshots. The
# per-user config files live in ../desktop and are linked by the machine.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  time.timeZone = lib.mkDefault "Europe/Berlin";
  i18n.defaultLocale = "en_US.UTF-8";

  nixpkgs.config.allowUnfree = true;

  boot.tmp.cleanOnBoot = true;

  # quiet boot: kernel messages stay on tty1, the login screen runs on tty2
  boot.consoleLogLevel = 3;
  boot.kernelParams = [
    "quiet"
    "console=tty1"
    "udev.log_level=3"
    "systemd.show_status=auto"
  ];
  # compressed RAM swap, used before any swap on disk
  zramSwap.enable = true;

  # maintenance

  nix.settings.auto-optimise-store = true;
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
    persistent = true; # catch up if the machine was off
  };
  boot.loader.systemd-boot.configurationLimit = lib.mkDefault 10;

  # networking

  networking.networkmanager.enable = true;
  networking.firewall.enable = true;
  networking.firewall.allowedTCPPorts = [ ];
  networking.firewall.allowedUDPPorts = [ ];
  services.resolved.enable = true;
  services.chrony.enable = true;

  # login

  services.greetd = {
    enable = true;
    # keeps boot and error output from drawing over the greeter
    useTextGreeter = true;
    settings.terminal.vt = lib.mkForce 2;
    settings.default_session = {
      user = "greeter";
      command = lib.concatStringsSep " " [
        (lib.getExe pkgs.tuigreet)
        "--time"
        "--remember"
        "--asterisks"
        "--cmd ${lib.getExe' config.programs.umbriel.package "start-umbriel"}"
      ];
    };
  };

  systemd.services.greetd.serviceConfig.TTYPath = lib.mkForce "/dev/tty2";

  # umbriel + noctalia

  programs.umbriel.enable = true;
  programs.noctalia.enable = true;

  # file picker etc. for apps that don't talk to the umbriel portal
  xdg.portal.extraPortals = [ pkgs.xdg-desktop-portal-gtk ];

  # electron/chromium apps run natively on wayland
  environment.sessionVariables.NIXOS_OZONE_WL = "1";

  # password prompts for apps that need root (mounting disks etc.);
  # Noctalia is the agent (shell.polkit_agent)
  security.polkit.enable = true;

  programs.dconf.enable = true;

  # hardware

  hardware.graphics.enable = true;

  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
    wireplumber.enable = true;
  };

  hardware.bluetooth.enable = true;
  hardware.bluetooth.powerOnBoot = false;
  services.blueman.enable = true;

  services.libinput.enable = true;

  # power

  services.upower.enable = true;
  services.power-profiles-daemon.enable = true;
  services.thermald.enable = lib.mkDefault true;
  services.logind.settings.Login = {
    HandleLidSwitch = "suspend";
    HandleLidSwitchExternalPower = "suspend";
    HandleLidSwitchDocked = "ignore";
    HandlePowerKey = "suspend";
  };

  services.fstrim.enable = true;
  services.fwupd.enable = true;

  # storage: automount usb drives, trash, mtp

  services.udisks2.enable = true;
  services.gvfs.enable = true;

  # printing
  # services.printing.enable = true;
  # services.avahi = {
  #   enable = true;
  #   nssmdns4 = true;
  # };

  # fonts

  fonts.packages = [
    pkgs.noto-fonts
    pkgs.noto-fonts-color-emoji
    pkgs.nerd-fonts.jetbrains-mono
  ];

  # apps

  programs.firefox.enable = true;

  environment.systemPackages = [
    pkgs.kitty

    # macOS-style shortcuts: Umbriel binds CMD+<key> to `mackey <apps>
    # [<terminals>]`, which types the given combo (e.g. ctrl+c) into the
    # focused window, or the second one if that window is a terminal.
    # A missing terminal combo means do nothing there.
    (pkgs.writeShellApplication {
      name = "mackey";
      runtimeInputs = [
        pkgs.wtype
        pkgs.jq
        config.programs.umbriel.package
      ];
      text = ''
        app_id=$(umbriel focused-window --json 2>/dev/null | jq -r '.app_id // empty') || true
        case "$app_id" in
          kitty | foot | Alacritty | com.mitchellh.ghostty) combo=''${2:-} ;;
          *) combo=$1 ;;
        esac
        [ -n "$combo" ] || exit 0

        IFS=+ read -ra parts <<<"$combo"
        key=''${parts[-1]}
        args=()
        for mod in "''${parts[@]:0:''${#parts[@]}-1}"; do args+=(-M "$mod"); done
        args+=(-k "$key")
        for mod in "''${parts[@]:0:''${#parts[@]}-1}"; do args+=(-m "$mod"); done
        wtype "''${args[@]}"
      '';
    })

    # clipboard
    pkgs.wl-clipboard

    # hardware keys and audio
    pkgs.brightnessctl
    pkgs.playerctl
    pkgs.pavucontrol

    # cli
    pkgs.nano
    pkgs.curl
    pkgs.gitMinimal
    pkgs.openssl
    pkgs.nvd
  ];

  services.openssh = {
    enable = true;
    allowSFTP = true;
    settings = {
      # AllowUsers = [];
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      # no rsa, no ecdsa. unknown names keep sshd from starting
      PubkeyAcceptedAlgorithms = lib.concatStringsSep "," [
        "ssh-ed25519"
        "sk-ssh-ed25519@openssh.com"
        "ssh-mldsa44-ed25519"
      ];
    };
    extraConfig = ''
      IgnoreRhosts yes
      AllowTcpForwarding yes
      AllowAgentForwarding no
      AllowStreamLocalForwarding no
      AuthenticationMethods publickey
    '';
  };

}
