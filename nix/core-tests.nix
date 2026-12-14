{
  lib,
  stdenv,
  swift,
  swiftpm,
}:

# Runs the tests of HaipakiCore, the state machine. They need no Apple
# frameworks, so this check also runs on Linux.
stdenv.mkDerivation {
  name = "haipaki-core-tests";

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../Package.swift
      ../Sources
      ../Tests
    ];
  };

  nativeBuildInputs = [
    swift
    swiftpm
  ];

  dontUseSwiftpmBuild = true;
  buildPhase = ''
    export HOME=$TMPDIR
    TERM=dumb swift test --disable-sandbox -j "$NIX_BUILD_CORES" | tee test.log
  '';

  installPhase = ''
    install -D -m 644 test.log $out/test.log
  '';
}
