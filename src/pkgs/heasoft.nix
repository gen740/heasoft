{
  lib,
  stdenv,
  fetchurl,
  buildEnv,
  python3,
  which,
  inetutils,
  file,
  ripgrep,
  perl,
  patchelf,
  gfortran,
  curl,
  readline,
  ncurses5,
  tcsh,
  tcl,
  wget,
  lynx,
  xorgproto,
  libX11,
  libXt,
  libpng,
  openblas,
  lsb-release,
  hostname,
  # Override with `heasoft.override { heasoftSrc = { version; url; sha256; }; }`.
  heasoftSrc ? {
    version = "6.37.1";
    url = "https://heasarc.gsfc.nasa.gov/FTP/software/lheasoft/lheasoft6.37.1/heasoft-6.37.1src.tar.gz";
    sha256 = "sha256-6Yd7STN0OtL1Myi0A04laUQxu8tgFvULAyi7+oSiVmI=";
  },
}:
let
  cxxStandard = if lib.versionAtLeast heasoftSrc.version "6.37.1" then "c++17" else "c++14";
  heasoftPython = python3.withPackages (
    ps: with ps; [
      setuptools
      wheel
      pip
      astropy
      scipy
      matplotlib
    ] ++ lib.optional (lib.versionAtLeast heasoftSrc.version "6.37") ps.hatchling
  );
  mergedXlibs = buildEnv {
    name = "merged-xlibs";
    paths = [
      libX11.dev
      libX11
      libXt.dev
      libXt
    ];
  };
in
stdenv.mkDerivation {
  pname = "heasoft";
  inherit (heasoftSrc) version;
  src = fetchurl {
    inherit (heasoftSrc) url sha256;
  };
  # Legacy C/Fortran sources trip -Werror=format-security and FORTIFY;
  # keep those off. The remaining hardening (stackprotector, relro,
  # bindnow, pic, strictoverflow, ...) builds cleanly and stays enabled.
  hardeningDisable = [
    "format"
    "fortify"
  ];
  nativeBuildInputs = [
    which
    inetutils
    file
    ripgrep
    perl
    patchelf
    gfortran
  ];
  # XSPEC 13.0.1 includes the component-group copy fix.
  patches = [ ../heasoftpy-install.patch ]
    ++ lib.optional (lib.versionOlder heasoftSrc.version "6.37.1") ../xspec-model-copy-component-groups.patch;
  buildInputs = [
    curl.dev
    readline
    ncurses5
    heasoftPython
    tcsh
    tcl
    wget
    lynx
    xorgproto
    mergedXlibs
    libpng.dev
    openblas
  ]
  ++ lib.optional (!stdenv.isDarwin) lsb-release;
  postPatch = ''
    substituteInPlace \
      ftools/guis/fitsTcl/configure.in \
      ftools/guis/fitsTcl/configure \
      --replace-fail "/usr/bin/curl-config" "curl-config"
    substituteInPlace BUILD_DIR/hwrap \
      --replace-fail '/bin/ls' 'ls'
    substituteInPlace swift/xrt/tasks/xrtpipeline/xrtpipeline \
      --replace-fail '/bin/cp' 'cp'
    xselflib=ftools/xselect/xselflib
    if [ -f "$xselflib/xsel_utils.cxx" ]; then
      xsel_ext=cxx
      xsel_c_ext=cxx
    else
      xsel_ext=f
      xsel_c_ext=c
    fi
    substituteInPlace "$xselflib/xsel_utils.$xsel_ext" \
      --replace-fail '/bin/rm -f ' 'rm -f ' \
      --replace-fail '/bin/mv ' 'mv '
    substituteInPlace "$xselflib/xsel_unix.$xsel_ext" \
      --replace-fail '/bin/cp ' 'cp ' \
      --replace-fail '/bin/rm -f ' 'rm -f ' \
      --replace-fail '/bin/mv -f ' 'mv -f ' \
      --replace-fail '/bin/cat ' 'cat '
    substituteInPlace "$xselflib/xsel_unix_c.$xsel_c_ext" \
      --replace-fail '/bin/ls ' 'ls '
    patchShebangs .
  '';
  makeFlags = [ "--no-print-directory" ];
  preConfigure = ''
    export PYTHON=${heasoftPython.interpreter}
    export FC=${gfortran}/bin/gfortran
    export FCFLAGS="$FCFLAGS -O2"
    export CFLAGS="$CFLAGS -O2 -I${xorgproto}/include"
    export CXXFLAGS="$CXXFLAGS -O2 -std=${cxxStandard} -L${libX11}/lib"
    export LDFLAGS="$LDFLAGS -L${mergedXlibs}/lib -L${lib.getLib gfortran.cc}/lib -lgfortran -L${openblas}/lib -lcblas"
    # HEASoft's sub-makes ignore the *FLAGS above, so warnings still
    # flood the log. NIX_CFLAGS_COMPILE is appended by the cc/gfortran
    # wrapper to *every* compile, bypassing HEASoft's own flags, so use
    # it to force-silence warnings. Also strip the C-only
    # -fmacro-prefix-map that the Darwin wrapper otherwise leaks into
    # gfortran (which warns it is not valid for Fortran).
    filtered="$(printf '%s' "''${NIX_CFLAGS_COMPILE:-}" | sed -E 's/-fmacro-prefix-map=[^[:space:]]*//g')"
    export NIX_CFLAGS_COMPILE="$filtered -w"
    unset MACOSX_DEPLOYMENT_TARGET
    cd BUILD_DIR
  '';
  preBuild = ''
    export HOME=$(mktemp -d)
    export LC_ALL=C
    export LANG=C
    patchShebangs .
  '';
  postInstall = ''
    mkdir -p "$out/nix-support"

    headas="$(
      find "$out" -maxdepth 1 -type d \
        \( -name 'aarch64*' -o -name 'x86_64*' \) \
        | head -n 1
    )"

    if [ -z "$headas" ]; then
      echo "HEASoft HEADAS directory not found under $out" >&2
      exit 1
    fi

    headas_name="$(basename "$headas")"

    ln -s "$headas_name/bin" "$out/bin"

    substituteInPlace "$headas/BUILD_DIR/headas-setup" \
      --replace-fail 'HOST_NAME=`hostname`' 'HOST_NAME=`${hostname}/bin/hostname`'
    substitute ${../heasoft-setup-hook.sh} "$out/nix-support/setup-hook" \
      --replace-fail '@heasoft@' "$headas"
  '';
  configureFlags = [
    "--x-includes=${mergedXlibs}/include"
    "--x-libraries=${mergedXlibs}/lib"
  ];
  preFixup = ''
    while IFS= read -r -d "" file; do
      if file "$file" | grep -qE 'ELF .*(shared object|executable)'; then
        rpath="$(patchelf --print-rpath "$file" 2>/dev/null || true)"

        if echo "$rpath" | grep -q '/build/'; then
          echo "Removing /build reference from RPATH: $file"
          new_rpath="$(
            echo "$rpath" \
              | tr ':' '\n' \
              | grep -v '/build/' \
              | paste -sd: - \
              || true
          )"
          patchelf --set-rpath "$new_rpath" "$file"
        fi
      fi
    done < <(find "$out" -type f -print0)
  '';
  meta = {
    description = "Unified release of HEASARC's FTOOLS, XANADU (XSPEC/Xronos/Ximage) and FITSIO software";
    homepage = "https://heasarc.gsfc.nasa.gov/docs/software/lheasoft/";
    # HEASoft is freely available but is fetched from upstream at build
    # time, not redistributed by this flake; its components carry their
    # own terms. See the LICENSE file in this repository for details.
    license = lib.licenses.free;
    sourceProvenance = [ lib.sourceTypes.fromSource ];
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
      "aarch64-darwin"
      "x86_64-darwin"
    ];
  };
}
