# heasoft-nix

Nix flake that packages the X-ray astronomy software stack as reproducible Nix
derivations:

| Package   | Upstream                              | Version (default) |
| --------- | ------------------------------------- | ----------------- |
| `heasoft` | NASA/GSFC HEASARC — HEASoft           | 6.37.1            |
| `xmmsas`  | ESA — XMM-Newton SAS                  | 22.1.0            |
| `caldb`   | NASA/GSFC HEASARC — CALDB setup files | —                 |

The flake builds the software from sources/binaries downloaded directly from the
official HEASARC/ESA servers. It does **not** redistribute that software — see
[License](#license) below.

### XSPEC model data

Starting with HEASoft 6.37, XSPEC spectral model data are distributed separately.
Use `ftgetmodeldata` with `localdir` pointing to a writable directory. In XSPEC,
run `xset mdatadir /path/to/model/data/` to use the downloaded files. The
[HEASARC model data guide](https://heasarc.gsfc.nasa.gov/docs/software/xspec/modeldata.html)
lists the files and versions available for each model.

## Supported systems

- `x86_64-linux`
- `aarch64-linux` (`xmmsas` runs under emulation; see below)
- `aarch64-darwin`
- `x86_64-darwin`

### XMM-SAS on aarch64-linux

ESA ships no aarch64-linux build of SAS. On `aarch64-linux`, `xmmsas` uses the
x86_64-linux tarball, relinked against x86_64-linux libraries from nixpkgs, and
the binaries run through qemu-user. Both the machine that builds it (a few
x86_64-linux dependencies are not in the binary cache) and the machine that
runs SAS must be able to execute x86_64 ELF binaries via binfmt_misc, e.g. on
NixOS:

```nix
boot.binfmt.emulatedSystems = [ "x86_64-linux" ];
```

Expect SAS tasks to be noticeably slower than on native hardware (roughly 2x
for compiled code, much more for interpreter-heavy work).

> **Note:** HEASoft is built from source and the XMM-SAS binary tarballs are
> patched for the Nix store, so the first build can take a while.

## Usage

This is a [flake-parts](https://flake.parts) flake. It exposes the packaging
logic both as ready-to-import **flake modules** (`flake.flakeModules.*`) and as
**parameterised module functions** (`flake.mkFlakeModules.*`) that let you
override the upstream source (version / URL / hash).

### As packages

```console
$ nix build github:gen740/heasoft#heasoft
$ nix build github:gen740/heasoft#xmmsas
$ nix build github:gen740/heasoft#caldb
```

### Overriding the upstream source with `.override`

Each package is built with `callPackage`, so the source can be swapped with
`.override` directly from `packages.<system>.*`:

```nix
inputs.heasoft.packages.${system}.heasoft.override {
  heasoftSrc = {
    version = "6.36";
    url = "https://heasarc.gsfc.nasa.gov/FTP/software/lheasoft/lheasoft6.36/heasoft-6.36src.tar.gz";
    sha256 = "sha256-9QkjHxyPqNyaqsPZDRRs5ogGUT1V/g8OHRZQjplUvos=";
  };
}
```

- `heasoft.override { heasoftSrc = { version; url; sha256; }; }`
- `xmmsas.override { xmmsasSrc = { <system> = { version; url; sha256; }; }; }`
- `caldb.override { caldbSrc = { url; sha256; }; caldbData = [ { url; sha256; } ]; }`

### As an overlay

`overlays.default` adds `heasoft`, `xmmsas`, and `caldb` to your own nixpkgs:

```nix
pkgs = import nixpkgs {
  inherit system;
  overlays = [ inputs.heasoft.overlays.default ];
};
```

### Importing the flake modules into your own flake

```nix
{
  inputs.heasoft.url = "github:gen740/heasoft";

  outputs = inputs@{ flake-parts, heasoft, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        heasoft.flakeModules.heasoft
        heasoft.flakeModules.xmmsas
        heasoft.flakeModules.caldb
      ];

      systems = [ "x86_64-linux" "aarch64-darwin" "x86_64-darwin" ];
    };
}
```

This adds `heasoft`, `xmmsas`, and `caldb` to `perSystem.packages`.

### Overriding the upstream source in the flake modules

Use `mkFlakeModules.*` to pin a different version, URL, or hash:

```nix
imports = [
  (heasoft.mkFlakeModules.heasoft {
    heasoftSrc = {
      version = "6.36";
      url = "https://heasarc.gsfc.nasa.gov/FTP/software/lheasoft/lheasoft6.36/heasoft-6.36src.tar.gz";
      sha256 = "sha256-9QkjHxyPqNyaqsPZDRRs5ogGUT1V/g8OHRZQjplUvos=";
    };
  })
];
```

`mkFlakeModules.xmmsas` takes a per-system `xmmsasSrc` attrset, and
`mkFlakeModules.caldb` accepts `caldbSrc` plus a `caldbData` list of
`{ url; sha256; }` calibration archives to unpack alongside the setup files.

## Environment setup

Each package ships a Nix setup hook, so adding it to a `devShell` (or any
environment that sources `nix-support/setup-hook`) configures the relevant
environment variables automatically:

- `heasoft` → exports `HEADAS` and sources `headas-init.sh`
- `xmmsas`  → exports `SAS_DIR` and sources `sas-setup.sh`
- `caldb`   → exports `CALDB` and sources `caldbinit.sh`

```nix
perSystem = { pkgs, config, ... }: {
  devShells.default = pkgs.mkShell {
    packages = [
      config.packages.heasoft
      config.packages.xmmsas
      config.packages.caldb
    ];
  };
};
```

Then:

```console
$ nix develop
$ fversion          # HEASoft (FTOOLS)
$ sasversion        # XMM-SAS
$ echo $CALDB       # CALDB root
```

## Repository layout

```
flake.nix                 # flake-parts entry point: packages, overlay, modules
src/pkgs/heasoft.nix      # HEASoft derivation (built from source)
src/pkgs/xmmsas.nix       # XMM-SAS derivation (binary tarball, store-patched)
src/pkgs/caldb.nix        # CALDB setup files (+ optional calibration data)
src/{heasoft,xmmsas,caldb}.nix  # flake modules wrapping src/pkgs/* via callPackage
src/*-setup-hook.sh       # environment hooks (HEADAS / SAS_DIR / CALDB)
src/*.patch               # build fixes applied during the HEASoft build
```

## License

The **packaging code** in this repository (the Nix expressions, flake
definitions, setup hooks, and patches) is licensed under the
[MIT License](./LICENSE).

The MIT License covers **only** this packaging code. HEASoft, the CALDB setup
files, and XMM-Newton SAS are third-party software downloaded from their
official upstream servers at build time; they are **not** redistributed here and
are governed by their own licenses and terms of use. By building or installing
them through this flake you are obtaining them from their upstream distributor
and are responsible for complying with those terms. See the `SCOPE OF THIS
LICENSE / NOTICE ON THIRD-PARTY SOFTWARE` section in [LICENSE](./LICENSE) for the
upstream sources and license pointers.
