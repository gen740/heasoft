{
  lib,
  pkgs,
  stdenv,
  stdenvNoCC,
  fetchurl,
  buildEnv,
  path,
  python312,
  bash,
  perl,
  which,
  file,
  cctools,
  patchelf,
  # Override with `xmmsas.override { xmmsasSrc = { <system> = { version; url; sha256; }; }; }`.
  xmmsasSrc ? {
    x86_64-linux = {
      version = "22.1.0";
      url = "https://heasarc.gsfc.nasa.gov/FTP/xmm/software/sas/22.1.0/Linux/Ubuntu24.04/sas_22.1.0-a8f2c2afa-20250304-ubuntu24.04-gcc13.3.0-x86_64.tgz";
      sha256 = "sha256-+AhdcbAjG5sh/HpFRXRslI9LxZINf6fM6VOytWC+2Iw=";
    };

    aarch64-darwin = {
      version = "22.1.0";
      url = "https://heasarc.gsfc.nasa.gov/FTP/xmm/software/sas/22.1.0/macOS/14.6/sas_22.1.0-a8f2c2afa-20250303-macOS14.6.1-gcc13.3.0-x86_64.tgz";
      sha256 = "sha256-Nd1EdqQtQ/nJfL2S29DSvwbyRQgnaO6XFuTA7GKrfOM=";
    };

    x86_64-darwin = {
      version = "22.1.0";
      url = "https://heasarc.gsfc.nasa.gov/FTP/xmm/software/sas/22.1.0/macOS/14.6/sas_22.1.0-a8f2c2afa-20250303-macOS14.6.1-gcc13.3.0-x86_64.tgz";
      sha256 = "sha256-Nd1EdqQtQ/nJfL2S29DSvwbyRQgnaO6XFuTA7GKrfOM=";
    };
  },
}:
let
  inherit (stdenv.hostPlatform) system;
  # There is no upstream aarch64-linux build. Use the x86_64-linux tarball,
  # link it against x86_64-linux libraries and let the kernel run it through
  # binfmt_misc + qemu-user (e.g. NixOS `boot.binfmt.emulatedSystems`).
  emulated = system == "aarch64-linux";
  srcSystem = if emulated then "x86_64-linux" else system;
  resolvedXmmsasSrc = xmmsasSrc.${srcSystem} or (throw "unsupported XMM-SAS system: ${system}");
  # Package set the Linux binaries are linked against at runtime.
  runtimePkgs = if emulated then import path { system = "x86_64-linux"; } else pkgs;
  # The macOS SAS tarball is an x86_64 build (run under Rosetta on aarch64),
  # so it needs x86_64 X libraries regardless of the host architecture.
  x86_64DarwinPkgs = import path { system = "x86_64-darwin"; };
  xLibs =
    p: with p; [
      libX11
      libXt
      libXft
      libXmu
      libXext
      libXaw
      libXrender
      libXrandr
      libXcursor
      libXinerama
      libSM
      libICE
      freetype
      fontconfig.lib
    ];
  xlibs-x86 = buildEnv {
    name = "xlibs";
    paths = xLibs x86_64DarwinPkgs;
  };
  # Not in the binary cache, so on aarch64-linux this x86_64-linux build also
  # needs the builder to run x86_64 code (the same binfmt setup as at runtime).
  curlGnuTls = runtimePkgs.curl.override {
    gnutlsSupport = true;
    http3Support = false;
    opensslSupport = false;
  };
  cfitsioLib = lib.getLib runtimePkgs.cfitsio;
  linuxRuntimeLibs = xLibs runtimePkgs ++ [
    cfitsioLib
    (lib.getLib curlGnuTls)
    (lib.getLib runtimePkgs.stdenv.cc.cc)
    runtimePkgs.zlib
  ];
in
stdenvNoCC.mkDerivation rec {
  inherit (resolvedXmmsasSrc) version;
  name = "xmmsas_${version}";
  src = fetchurl {
    inherit (resolvedXmmsasSrc) url sha256;
  };
  nativeBuildInputs = [
    python312
    bash
    which
    file
  ]
  ++ lib.optionals stdenv.isDarwin [ cctools ]
  ++ lib.optionals (!stdenv.isDarwin) [ patchelf ];
  buildInputs =
    lib.optionals stdenv.isDarwin [ xlibs-x86 ] ++ lib.optionals (!stdenv.isDarwin) linuxRuntimeLibs;
  unpackPhase = ''
    tar -xvf $src
  '';
  postPatch = ''
    patchShebangs install.sh

    # configure_install is unpacked by install.sh itself, so patchShebangs
    # cannot reach its `#!/bin/bash`; run it through bash instead. Only touch
    # the line that invokes it: install.sh also tests `-f "./configure_install"`,
    # and rewriting that test makes install.sh skip configure_install entirely.
    sed -i 's|^\./configure_install$|${bash}/bin/bash ./configure_install|' install.sh
    grep -q '^${bash}/bin/bash ./configure_install$' install.sh
  '';
  installPhase = ''
    export SAS_PERL=${perl}/bin/perl
    ./install.sh
    sasdir="$(cd xmmsas_${version}* && pwd)"
    # install.sh reports failures but still exits 0; setsas.sh is the last
    # thing configure_install writes, so use it to check the install finished.
    if [ ! -f "$sasdir/setsas.sh" ]; then
      echo "XMM-SAS install.sh / configure_install did not complete" >&2
      exit 1
    fi
    # configure_install hardcodes the build directory into setsas.{sh,csh}.
    substituteInPlace "$sasdir/setsas.sh" "$sasdir/setsas.csh" \
      --replace-fail "$sasdir" "$out"
    # change_perl_shebang keeps the original scripts as *.old; drop them so
    # they do not end up on PATH. (The only *.old files shipped upstream are
    # under lib/data.)
    find "$sasdir/bin" "$sasdir/lib/perl5" -name '*.old' -delete
    mkdir -p $out
    mv "$sasdir"/* $out
    mkdir -p $out/nix-support
    substitute ${../xmmsas-setup-hook.sh} $out/nix-support/setup-hook \
      --replace-fail '@xmmsas@' "$out"
  '';
  preFixup =
    if stdenv.isDarwin then
      ''
        find "$out" -type f | while read -r file; do
          if file "$file" | grep -qE 'Mach-O.*(dynamically linked shared library|executable)'; then
            if otool -L "$file" | grep -q "/opt/X11"; then
              echo "Patching $file"
              install_name_tool -add_rpath ${xlibs-x86}/lib "$file"
              # /opt/X11/lib/libFoo.N.dylib -> @rpath/libFoo.dylib (from xlibs-x86)
              otool -L "$file" | awk '$1 ~ "^/opt/X11/lib/" { print $1 }' | while read -r dep; do
                base="$(basename "$dep")"
                install_name_tool -change "$dep" "@rpath/''${base%%.*}.dylib" "$file"
              done
              if otool -L "$file" | grep -q "/opt/X11"; then
                echo "Error: $file still has /opt/X11 in its dependencies"
                exit 1
              fi
            fi
          fi
        done
      ''
    else
      ''
        substituteInPlace "$out/sas-setup.sh" \
          --replace-fail \
            'LIBRARY_PATH=$SAS_DIR/libsys:$SAS_DIR/libextra:$LIBRARY_PATH' \
            'LIBRARY_PATH=${cfitsioLib}/lib:$SAS_DIR/libsys:$SAS_DIR/libextra:$LIBRARY_PATH' \
          --replace-fail \
            'LD_LIBRARY_PATH=$SAS_DIR/libsys:$SAS_DIR/libextra:$LD_LIBRARY_PATH' \
            'LD_LIBRARY_PATH=${cfitsioLib}/lib:$SAS_DIR/libsys:$SAS_DIR/libextra:$LD_LIBRARY_PATH'

        for libdir in "$out/libsys" "$out/libextra"; do
          if [ -d "$libdir" ]; then
            find "$libdir" -maxdepth 1 -name 'libstdc++.so*' -delete
          fi
        done

        while IFS= read -r -d "" file; do
          if file "$file" | grep -qE 'ELF .*(shared object|executable)'; then
            patchelf --set-rpath "$out/lib:${cfitsioLib}/lib:$out/libextra:${lib.makeLibraryPath linuxRuntimeLibs}" "$file"

            if patchelf --print-interpreter "$file" >/dev/null 2>&1; then
              patchelf --set-interpreter ${runtimePkgs.stdenv.cc.bintools.dynamicLinker} "$file"
            fi
          fi
        done < <(find "$out" -type f -print0)
      '';
  dontBuild = true;
}
