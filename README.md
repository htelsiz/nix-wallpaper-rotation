# nix-wallpaper-rotation

Cross-platform random wallpaper rotation for NixOS and macOS via Home Manager.

Ships with five pinned collections (about 2,000 wallpapers); [Catppuccin Mocha](https://github.com/orangci/walls-catppuccin-mocha) is on by default. Pick more by name, or bring your own. Then `wp vibe nature` and an LLM chooses what rotates.

## Install

Add the flake input and import the module:

```nix
# flake.nix
{
  inputs.wallpaper-rotation.url = "https://flakehub.com/f/htelsiz/nix-wallpaper-rotation/*";

  outputs = { self, nixpkgs, home-manager, wallpaper-rotation, ... }: {
    # In your Home Manager config:
    homeConfigurations."user" = home-manager.lib.homeManagerConfiguration {
      modules = [
        wallpaper-rotation.homeManagerModules.default
        {
          services.wallpaper-rotation.enable = true;
        }
      ];
    };
  };
}
```

## Options

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `services.wallpaper-rotation.enable` | bool | `false` | Enable wallpaper rotation |
| `services.wallpaper-rotation.interval` | int | `900` | Rotation interval in seconds |
| `services.wallpaper-rotation.presets` | list of names | `[ "catppuccin-mocha" ]` | Built-in collections to rotate through (see below) |
| `services.wallpaper-rotation.collections` | list of packages | `[ ]` | Extra wallpaper collection derivations |

## Presets

| Name | Source | Images |
|------|--------|--------|
| `catppuccin-mocha` | [orangci/walls-catppuccin-mocha](https://github.com/orangci/walls-catppuccin-mocha) | 330 |
| `catppuccin` | [zhichaoh/catppuccin-wallpapers](https://github.com/zhichaoh/catppuccin-wallpapers) | 242 |
| `aesthetic` | [D3Ext/aesthetic-wallpapers](https://github.com/D3Ext/aesthetic-wallpapers) | 375 |
| `nordic` | [linuxdotexe/nordic-wallpapers](https://github.com/linuxdotexe/nordic-wallpapers) | 550 |
| `frenzy` | [FrenzyExists/wallpapers](https://github.com/FrenzyExists/wallpapers) | 488 |

```nix
services.wallpaper-rotation = {
  enable = true;
  presets = [ "catppuccin-mocha" "nordic" "aesthetic" ];
};
```

Each preset is pinned to a commit and symlinked to `~/.local/share/wallpapers/<name>`.

## `wp` — wallpapers by vibe

The module installs `wp`. Type a vibe in plain words; an LLM picks the wallpapers that fit it and the rotation cycles through that set.

```sh
wp index                      # once: Gemini tags every wallpaper (resumable, cached)
wp vibe nature                # the LLM picks the nature wallpapers; one goes up now
wp vibe "cozy rainy night"    # any words work: mood, content, palette, style
wp vibe                       # show the current vibe
wp vibe off                   # back to everything
wp                            # next wallpaper from the vibe set (what the timer runs)
wp list                       # collections and index coverage
wp current / wp open          # the file on screen / open it in the viewer
```

The index lives in `$XDG_STATE_HOME/wallpaper-rotation/index.json` (subject, tags, mood, colors, style per image, from 384px thumbnails, 12 per request). The model is `gemini-3.8-flash`, override with `WP_MODEL`. The key is read from `GEMINI_API_KEY`, then `~/.config/wp/env` (a `GEMINI_API_KEY=...` line), then the sops-nix user secret `google_api_key`.

The rotation timer (systemd user timer on Linux, launchd agent on macOS) just runs `wp`, so a vibe set from the shell is what rotates. A handy alias: `nextwp = "wp"`. Outside Home Manager: `nix run github:htelsiz/nix-wallpaper-rotation -- vibe nature`.

## Custom collections

Any derivation whose tree contains `.png`/`.jpg` files works; they are added to the presets.

```nix
services.wallpaper-rotation = {
  enable = true;
  interval = 1800; # 30 minutes
  collections = [
    (pkgs.fetchFromGitHub {
      owner = "iQuickDev";
      repo = "catppuccin-wallpapers";
      rev = "main";
      hash = "sha256-ABCDEF..."; # nix-prefetch-url --unpack
    })
  ];
};
```

## Platforms

- **macOS** — launchd agent, sets wallpaper via osascript across all desktops/spaces
- **NixOS/KDE** — systemd user timer, sets wallpaper via `plasma-apply-wallpaperimage`

## Manual trigger

```bash
# macOS
launchctl kickstart -k gui/$(id -u)/org.nixos.wallpaper-rotation

# NixOS
systemctl --user start wallpaper-rotation.service
```
