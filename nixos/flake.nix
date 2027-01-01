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
        # NAS storage lane (ADR-0031). Config filled from the live
        # installer session 2026-12-20; install via nixos-install --flake
        # per docs/backstage/systems/nas/docs/pool-rebuild.md.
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
