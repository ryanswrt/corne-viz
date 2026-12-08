{
  description = "CorneViz — Zero-flash floating macOS layer HUD for Corne v4 and Vial/VIA QMK keyboards";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      darwinSystems = [
        "aarch64-darwin"
        "x86_64-darwin"
      ];
      forEachSystem = f: nixpkgs.lib.genAttrs darwinSystems (system: f nixpkgs.legacyPackages.${system});

      mkPackage =
        pkgs:
        let
          sdk =
            if pkgs ? apple-sdk_15 then
              pkgs.apple-sdk_15
            else if pkgs ? apple-sdk_14 then
              pkgs.apple-sdk_14
            else
              null;
        in
        pkgs.callPackage ./nix/package.nix {
          apple-sdk = sdk;
        };
    in
    {
      packages = forEachSystem (pkgs: rec {
        corne-viz = mkPackage pkgs;
        default = corne-viz;
      });

      apps = forEachSystem (pkgs: {
        default = {
          type = "app";
          program = "${self.packages.${pkgs.system}.default}/bin/corne-viz";
        };
      });

      checks = forEachSystem (pkgs: {
        corne-viz = self.packages.${pkgs.system}.default;
      });

      overlays.default = final: _prev: {
        corne-viz = mkPackage final;
      };

      devShells = forEachSystem (pkgs: {
        default = pkgs.mkShell {
          inputsFrom = [ self.packages.${pkgs.system}.default ];
        };
      });
    };
}
