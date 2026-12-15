{
  description = "QuietOS (White Knuckle) NixOS dotfiles for Niri + QuietOS-Amber cursor + optional/extensible SAPS";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      supportedSystems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;
    in
    {
      # Подключаемые NixOS-модули: можно брать только оформление или вместе со встроенным SAPS
      nixosModules = {
        quietos-rice = import ./modules/quietos-rice;
        saps = import ./modules/saps;
        default = { ... }: {
          imports = [
            self.nixosModules.quietos-rice
            self.nixosModules.saps
          ];
        };
      };

      # Отдельные пакеты (например, можно поставить только курсор QuietOS-Amber)
      packages = forAllSystems (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          palette = import ./modules/quietos-rice/palette.nix;
          cursor = import ./modules/quietos-rice/cursor.nix { inherit pkgs palette; };
        in
        {
          quietos-cursor = cursor.package;
          default = cursor.package;
        }
      );
    };
}
