# Flake module exposing `packages.caldb`. Defaults live in ./pkgs/caldb.nix;
# arguments here are only forwarded when given (mkFlakeModules.caldb).
{
  caldbSrc ? null,
  caldbData ? null,
}:
_: {
  perSystem =
    { pkgs, lib, ... }:
    {
      packages.caldb = pkgs.callPackage ./pkgs/caldb.nix (
        lib.optionalAttrs (caldbSrc != null) { inherit caldbSrc; }
        // lib.optionalAttrs (caldbData != null) { inherit caldbData; }
      );
    };
}
