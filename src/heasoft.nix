# Flake module exposing `packages.heasoft`. Defaults live in ./pkgs/heasoft.nix;
# `heasoftSrc` here is only forwarded when given (mkFlakeModules.heasoft).
{
  heasoftSrc ? null,
}:
_: {
  perSystem =
    { pkgs, lib, ... }:
    {
      packages.heasoft = pkgs.callPackage ./pkgs/heasoft.nix (
        lib.optionalAttrs (heasoftSrc != null) { inherit heasoftSrc; }
      );
    };
}
