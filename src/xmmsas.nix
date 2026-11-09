# Flake module exposing `packages.xmmsas`. Defaults live in ./pkgs/xmmsas.nix;
# `xmmsasSrc` here is only forwarded when given (mkFlakeModules.xmmsas).
{
  xmmsasSrc ? null,
}:
_: {
  perSystem =
    { pkgs, lib, ... }:
    {
      packages.xmmsas = pkgs.callPackage ./pkgs/xmmsas.nix (
        lib.optionalAttrs (xmmsasSrc != null) { inherit xmmsasSrc; }
      );
    };
}
