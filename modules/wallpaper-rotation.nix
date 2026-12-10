# =============================================================================
# Wallpaper Rotation — Home Manager Module
# =============================================================================
# Cross-platform random wallpaper rotation with named, pinned collections
# (`presets`) plus any extra derivations (`collections`).
#
#   macOS:    launchd agent using osascript
#   KDE:      plasma-apply-wallpaperimage
#   Noctalia: noctalia-shell IPC (niri/Quickshell-based)
#   GNOME:    gsettings
#   Sway:     swaymsg output * bg <path> fill
#   Hyprland: hyprctl hyprpaper wallpaper
#   Generic:  swaybg / feh fallback
#
# Usage in your flake:
#   imports = [ nix-wallpaper-rotation.homeManagerModules.default ];
#   services.wallpaper-rotation.enable = true;
#   services.wallpaper-rotation.presets = [ "catppuccin-mocha" "nordic" ];
# =============================================================================

{ config, lib, pkgs, ... }:

let
  cfg = config.services.wallpaper-rotation;
  isDarwin = pkgs.stdenv.isDarwin;

  # Built-in wallpaper collections, pinned. Pick them by name with
  # `services.wallpaper-rotation.presets`; add your own derivations with
  # `services.wallpaper-rotation.collections`.
  presets = {
    catppuccin-mocha = {
      description = "orangci/walls-catppuccin-mocha — Catppuccin Mocha, 330 images";
      owner = "orangci";
      repo = "walls-catppuccin-mocha";
      rev = "7bfdf10d16ad3a689f9f0cf3a0930da3d1a245a8";
      hash = "sha256-N+MZHSRcwOldS5Ai8B3YfKquKs9oeUW/GkV1iKM5+i8=";
    };
    catppuccin = {
      description = "zhichaoh/catppuccin-wallpapers — all Catppuccin flavours, 242 images";
      owner = "zhichaoh";
      repo = "catppuccin-wallpapers";
      rev = "1023077979591cdeca76aae94e0359da1707a60e";
      hash = "sha256-h+cFlTXvUVJPRMpk32jYVDDhHu1daWSezFcvhJqDpmU=";
    };
    aesthetic = {
      description = "D3Ext/aesthetic-wallpapers — anime, landscapes, minimal, 375 images";
      owner = "D3Ext";
      repo = "aesthetic-wallpapers";
      rev = "e34f05935c5b768f4c016b0893924d18ec1dba61";
      hash = "sha256-1b0J5Fn+nQ74rZNEHoghFW/iTbFq2hnjCafP4hAGeJ0=";
    };
    nordic = {
      description = "linuxdotexe/nordic-wallpapers — Nord palette, 550 images";
      owner = "linuxdotexe";
      repo = "nordic-wallpapers";
      rev = "7a8e3bcabafbefd1c5b19229841b9bf377a4b765";
      hash = "sha256-clRGfUqKD4/v5bNj/lI5pKDdf6qraZXJBWZtBLLqF50=";
    };
    frenzy = {
      description = "FrenzyExists/wallpapers — mixed photography and art, 488 images";
      owner = "FrenzyExists";
      repo = "wallpapers";
      rev = "58db85af2bee1fbeb8ec48d60133f86952e833f7";
      hash = "sha256-ESQKf/yveEvA3Eioaz2GyIuc5X1oS3Prnv0pUg7tdmg=";
    };
  };

  presetCollection = name: pkgs.fetchFromGitHub {
    inherit (presets.${name}) owner repo rev hash;
  };

  wallDir = "$HOME/.local/share/wallpapers";

  darwinScript = lib.getExe (pkgs.writeShellApplication {
    name = "wallpaper-rotate";
    runtimeInputs = with pkgs; [ findutils coreutils ];
    text = ''
      [ -d "${wallDir}" ] || exit 0
      wall=$(find -L "${wallDir}" -type f \( -name '*.png' -o -name '*.jpg' -o -name '*.jpeg' \) | shuf -n1)
      [ -n "$wall" ] || exit 0
      /usr/bin/osascript -e "tell application \"System Events\" to set picture of every desktop to \"$wall\""
    '';
  });

  linuxScript = lib.getExe (pkgs.writeShellApplication {
    name = "wallpaper-rotate";
    runtimeInputs = with pkgs; [ findutils coreutils ];
    text = ''
      wall=$(find -L "${wallDir}" -type f \( -name '*.png' -o -name '*.jpg' -o -name '*.jpeg' \) | shuf -n1)
      [ -n "$wall" ] || exit 0

      desktop="''${XDG_CURRENT_DESKTOP:-}"

      # KDE Plasma
      if [ "$desktop" = "KDE" ] && command -v plasma-apply-wallpaperimage &>/dev/null; then
        plasma-apply-wallpaperimage "$wall" 2>/dev/null
        exit 0
      fi

      # Noctalia Shell (niri / Quickshell-based Wayland shell)
      # NixOS wraps quickshell in a shell-script wrapper, so its /proc/PID/comm
      # is `.quickshell-wra` (truncated `.quickshell-wrapped`), not `quickshell`.
      # `pgrep -x quickshell` (exact comm match) misses it. Match the full
      # command line instead so this works on both Nix and non-Nix distros.
      if command -v noctalia-shell &>/dev/null && pgrep -f '/quickshell\b' &>/dev/null; then
        noctalia-shell ipc call wallpaper set "$wall" ""
        exit 0
      fi

      # GNOME
      if [ "$desktop" = "GNOME" ] && command -v gsettings &>/dev/null; then
        gsettings set org.gnome.desktop.background picture-uri "file://$wall"
        gsettings set org.gnome.desktop.background picture-uri-dark "file://$wall"
        exit 0
      fi

      # Sway
      if [ "$desktop" = "sway" ] || [ "''${SWAYSOCK:-}" != "" ]; then
        if command -v swaymsg &>/dev/null; then
          swaymsg output '*' bg "$wall" fill
          exit 0
        fi
      fi

      # Hyprland
      if [ "$desktop" = "Hyprland" ] && command -v hyprctl &>/dev/null; then
        hyprctl hyprpaper wallpaper ",$wall"
        exit 0
      fi

      # Fallback: swaybg (kills previous instance, starts new one)
      if command -v swaybg &>/dev/null; then
        pkill swaybg 2>/dev/null || true
        swaybg -i "$wall" -m fill &
        disown
        exit 0
      fi

      # Fallback: feh (X11)
      if command -v feh &>/dev/null; then
        feh --bg-fill "$wall"
        exit 0
      fi

      echo "wallpaper-rotate: no supported wallpaper setter found" >&2
      exit 1
    '';
  });
in
{
  options.services.wallpaper-rotation = {
    enable = lib.mkEnableOption "random wallpaper rotation";

    interval = lib.mkOption {
      type = lib.types.int;
      default = 900;
      description = "Rotation interval in seconds (default: 900 = 15 minutes).";
    };

    presets = lib.mkOption {
      type = lib.types.listOf (lib.types.enum (builtins.attrNames presets));
      default = [ "catppuccin-mocha" ];
      example = [ "catppuccin-mocha" "nordic" "aesthetic" ];
      description = ''
        Built-in collections to rotate through, by name:
        ${lib.concatStringsSep "\n" (lib.mapAttrsToList (n: p: "- `${n}`: ${p.description}") presets)}
      '';
    };

    collections = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      description = "Extra wallpaper collection derivations to symlink, in addition to the presets.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Symlink wallpaper collections into ~/.local/share/wallpapers/
    home.file =
      (lib.listToAttrs (map (name: {
        name = ".local/share/wallpapers/${name}";
        value = { source = presetCollection name; };
      }) cfg.presets))
      // (lib.listToAttrs (lib.imap0 (i: coll: {
        name = ".local/share/wallpapers/collection-${toString i}";
        value = { source = coll; };
      }) cfg.collections));

    # macOS: launchd agent
    launchd.agents.wallpaper-rotation = lib.mkIf isDarwin {
      enable = true;
      config = {
        ProgramArguments = [ darwinScript ];
        RunAtLoad = true;
        StartInterval = cfg.interval;
      };
    };

    # Linux: systemd user service + timer
    systemd.user.services.wallpaper-rotation = lib.mkIf (!isDarwin) {
      Unit = {
        Description = "Random wallpaper rotation";
        After = [ "graphical-session.target" ];
      };
      Service = {
        Type = "oneshot";
        ExecStart = linuxScript;
      };
    };

    systemd.user.timers.wallpaper-rotation = lib.mkIf (!isDarwin) {
      Unit.Description = "Random wallpaper rotation timer";
      Timer = {
        OnStartupSec = "10";
        OnUnitActiveSec = "${toString cfg.interval}";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
  };
}
