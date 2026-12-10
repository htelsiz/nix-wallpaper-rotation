{
  description = "Cross-platform wallpaper rotation for NixOS and macOS via Home Manager";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
  let
    systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" "x86_64-darwin" ];
    forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
  in
  {
    homeManagerModules = {
      wallpaper-rotation = import ./modules/wallpaper-rotation.nix;
      default = self.homeManagerModules.wallpaper-rotation;
    };

    # `nix run github:htelsiz/nix-wallpaper-rotation -- vibe nature` — the wp
    # command on its own, outside Home Manager (same code the module installs).
    packages = forAll (pkgs: rec {
      wp = (import ./modules/wp-package.nix) { inherit pkgs; };
      default = wp;
    });
  };
}
