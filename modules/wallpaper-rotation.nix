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
#
# Installs `wp`: `wp vibe "cozy rainy night"` has an LLM (Gemini) pick the
# matching wallpapers from a one-time tag index (`wp index`) and the timer
# then cycles through that set. Key: GEMINI_API_KEY, ~/.config/wp/env or the
# sops-nix user secret google_api_key.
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

  wp = import ./wp-package.nix { inherit pkgs; };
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
    home.packages = [ wp ];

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
        ProgramArguments = [ (lib.getExe wp) ];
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
        ExecStart = lib.getExe wp;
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
