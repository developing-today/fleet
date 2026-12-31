{
  description = "developing-today fleet umbrella — canonical shared pins";

  # This flake exists to be the fleet's single nixpkgs pin source.
  # Consumer repos (opencode, openchamber, code) declare:
  #
  #   inputs.fleet.url = "github:dezren39/fleet";
  #   inputs.nixpkgs.follows = "fleet/nixpkgs";
  #
  # so every repo builds against the SAME nixpkgs revision and their
  # dev shells share one store closure instead of three overlapping
  # ones. The pin is always a nixpkgs-unstable CHANNEL TIP revision —
  # by definition the newest revision Hydra has fully evaluated and
  # built for the channel, which maximises cache.nixos.org hit rate.
  # Never pin an arbitrary master snapshot here.
  #
  # To move the fleet: update the rev below to the current
  # nixpkgs-unstable tip, run `nix flake lock`, merge; then each
  # consumer runs `nix flake lock` to pick it up.
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/c844c734907996d0ba3628f9b4815934b41e6248";
  };

  outputs =
    { self, nixpkgs, ... }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forEachSystem = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # Exposed so tooling can read the pin without parsing the lock.
      fleetNixpkgsRev = nixpkgs.rev;

      # `nix run .#format -- <files>`: treefmt with this repo's
      # formatters (treefmt.toml) from the pinned nixpkgs. Used by
      # .github/workflows/auto-format.yml (dezren39/fleet#89).
      apps = forEachSystem (pkgs: {
        format = {
          type = "app";
          program = "${pkgs.writeShellScript "fleet-format" ''
            export PATH="${
              pkgs.lib.makeBinPath [
                pkgs.treefmt
                pkgs.nixfmt
                pkgs.shfmt
              ]
            }:$PATH"
            exec treefmt --no-cache "$@"
          ''}";
        };
      });
    };
}
