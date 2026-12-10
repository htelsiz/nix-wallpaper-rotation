# The `wp` command (and its LLM helper `wp-llm`), as a plain package so it can be
# built with `nix build .#wp` or run with `nix run`, and reused by the module.
{ pkgs }:
let
  inherit (pkgs) lib;
  isDarwin = pkgs.stdenv.isDarwin;

  wallDir = "$HOME/.local/share/wallpapers";

  # Platform-specific "put this file on screen" shell function.
  darwinSetter = ''
    set_wallpaper() {
      /usr/bin/osascript -e "tell application \"System Events\" to set picture of every desktop to \"$1\""
    }
  '';

  linuxSetter = ''
    set_wallpaper() {
      local wall="$1"
      local desktop="''${XDG_CURRENT_DESKTOP:-}"

      # KDE Plasma
      if [ "$desktop" = "KDE" ] && command -v plasma-apply-wallpaperimage &>/dev/null; then
        plasma-apply-wallpaperimage "$wall" 2>/dev/null
        return 0
      fi

      # Noctalia Shell (niri / Quickshell-based Wayland shell)
      # NixOS wraps quickshell in a shell-script wrapper, so its /proc/PID/comm
      # is `.quickshell-wra` (truncated `.quickshell-wrapped`), not `quickshell`.
      # `pgrep -x quickshell` (exact comm match) misses it. Match the full
      # command line instead so this works on both Nix and non-Nix distros.
      if command -v noctalia-shell &>/dev/null && pgrep -f '/quickshell\b' &>/dev/null; then
        noctalia-shell ipc call wallpaper set "$wall" ""
        return 0
      fi

      # GNOME
      if [ "$desktop" = "GNOME" ] && command -v gsettings &>/dev/null; then
        gsettings set org.gnome.desktop.background picture-uri "file://$wall"
        gsettings set org.gnome.desktop.background picture-uri-dark "file://$wall"
        return 0
      fi

      # Sway
      if [ "$desktop" = "sway" ] || [ "''${SWAYSOCK:-}" != "" ]; then
        if command -v swaymsg &>/dev/null; then
          swaymsg output '*' bg "$wall" fill
          return 0
        fi
      fi

      # Hyprland
      if [ "$desktop" = "Hyprland" ] && command -v hyprctl &>/dev/null; then
        hyprctl hyprpaper wallpaper ",$wall"
        return 0
      fi

      # Fallback: swaybg (kills previous instance, starts new one)
      if command -v swaybg &>/dev/null; then
        pkill swaybg 2>/dev/null || true
        swaybg -i "$wall" -m fill &
        disown
        return 0
      fi

      # Fallback: feh (X11)
      if command -v feh &>/dev/null; then
        feh --bg-fill "$wall"
        return 0
      fi

      echo "wp: no supported wallpaper setter found" >&2
      return 1
    }
  '';

  # `wp-llm` — the brain: Gemini tags every wallpaper once (cached in
  # $XDG_STATE_HOME/wallpaper-rotation/index.json) and picks the set for a vibe.
  wpLlm = pkgs.writeShellApplication {
    name = "wp-llm";
    runtimeInputs = [ (pkgs.python3.withPackages (ps: with ps; [ pydantic httpx pillow ])) ];
    text = ''exec python3 ${./wp_llm.py} "$@"'';
  };

  # `wp` — the command line. The rotation timer runs `wp` with no arguments.
  #
  #   wp                 next wallpaper: random from the vibe set, or from everything
  #   wp vibe <words>    "nature", "cozy rainy night", "cyberpunk city"... the LLM picks
  #                      the matching wallpapers (from the index) and rotation cycles them
  #   wp vibe            show the current vibe
  #   wp vibe off        back to everything
  #   wp index           tag wallpapers not yet in the index (one-time, resumable)
  #   wp list            collections and index coverage
  #   wp current         the file on screen now
  #   wp open            open it in the default image viewer
  wp = pkgs.writeShellApplication {
    name = "wp";
    runtimeInputs = with pkgs; [ findutils coreutils wpLlm ];
    text = ''
      wallDir="${wallDir}"
      stateDir="''${XDG_STATE_HOME:-$HOME/.local/state}/wallpaper-rotation"
      mkdir -p "$stateDir"
      vibeFile="$stateDir/vibe"
      vibeSet="$stateDir/vibe.files"
      currentFile="$stateDir/current"
      export WP_WALL_DIR="$wallDir" WP_STATE_DIR="$stateDir"

      ${if isDarwin then darwinSetter else linuxSetter}

      collections() {
        [ -d "$wallDir" ] || return 0
        find "$wallDir" -mindepth 1 -maxdepth 1 \( -type d -o -type l \) -printf '%f\n' | sort
      }

      images_in() {
        find -L "$1" -type f \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' \)
      }

      current_vibe() {
        [ -f "$vibeFile" ] && cat "$vibeFile" || true
      }

      # The rotation pool: the vibe set when a vibe is on, else every wallpaper.
      pick() {
        if [ -s "$vibeSet" ]; then
          shuf -n1 "$vibeSet"
        else
          images_in "$wallDir" | shuf -n1
        fi
      }

      apply() {
        local wall="$1"
        if [ -z "$wall" ]; then
          echo "wp: no wallpapers found in $wallDir" >&2
          exit 1
        fi
        set_wallpaper "$wall" && echo "$wall" > "$currentFile"
        echo "$wall"
      }

      usage() {
        cat <<USAGE
      wp — wallpapers by vibe
        wp               next wallpaper (from the vibe set, or everything)
        wp vibe <words>  e.g. 'nature', 'cozy rainy night', 'cyberpunk city':
                         an LLM picks the matching wallpapers; rotation cycles them
        wp vibe          show the current vibe
        wp vibe off      back to everything
        wp index         tag wallpapers not yet indexed (needed once; resumable)
        wp list          collections and index coverage
        wp current       the wallpaper on screen
        wp open          open it in the image viewer
      USAGE
      }

      cmd="''${1:-}"
      case "$cmd" in
        "" | next)
          apply "$(pick)"
          ;;
        vibe)
          shift
          case "''${1:-}" in
            "") wp-llm status | tail -1 ;;
            off | all | any | none)
              rm -f "$vibeFile" "$vibeSet"
              echo "vibe off: rotating through everything"
              ;;
            *)
              wp-llm pick "$*" || exit 1
              apply "$(pick)"
              ;;
          esac
          ;;
        index)
          shift
          wp-llm index "$@"
          ;;
        list)
          for c in $(collections); do
            printf '%-20s %5d\n' "$c" "$(images_in "$wallDir/$c" | wc -l)"
          done
          wp-llm status
          ;;
        current)
          [ -f "$currentFile" ] && cat "$currentFile" || echo "wp: nothing set by wp yet" >&2
          ;;
        open)
          [ -f "$currentFile" ] || { echo "wp: nothing set by wp yet" >&2; exit 1; }
          ${if isDarwin then "open" else "xdg-open"} "$(cat "$currentFile")"
          ;;
        -h | --help | help)
          usage
          ;;
        *)
          echo "wp: unknown command '$cmd' (did you mean: wp vibe $cmd)" >&2
          exit 1
          ;;
      esac
    '';
  };
in
wp
