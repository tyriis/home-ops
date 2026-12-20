{
  description = "NixOS hosts of the techtales docker-lane fleet (spec 2026-11-07)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    {
      nixosConfigurations = {
        bifrost = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          modules = [
            ./modules/docker-lane.nix
            ./modules/hardening.nix
            ./hosts/bifrost.nix
          ];
        };
        # DRAFT — not buildable until hardware-nas.nix is regenerated from
        # the installer and REPLACE- placeholders are filled. Do not deploy
        # before the nixos-zfs-nas Phase-1 order has been followed.
        nas = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          modules = [
            ./modules/docker-lane.nix
            ./modules/hardening.nix
            ./hosts/nas.nix
          ];
        };
      };
    };
}
