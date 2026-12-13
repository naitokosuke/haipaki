{
  lib,
  stdenv,
  swift,
  swiftpm,
}:

# Builds haipaki.app. The binary is ad-hoc signed by the linker. A stable
# signing identity, so that the Accessibility permission survives rebuilds,
# is applied outside the Nix store (see README.md).
stdenv.mkDerivation {
  pname = "haipaki";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../Package.swift
      ../Sources
      ../Tests # SwiftPM needs every target's directory, even unbuilt ones
      ../Resources
    ];
  };

  nativeBuildInputs = [
    swift
    swiftpm
  ];

  preBuild = ''
    export HOME=$TMPDIR
  '';

  installPhase = ''
    runHook preInstall
    app=$out/Applications/haipaki.app
    install -D -m 755 "$(swiftpmBinPath)/haipaki" "$app/Contents/MacOS/haipaki"
    install -D -m 644 Resources/Info.plist "$app/Contents/Info.plist"
    mkdir -p $out/bin
    ln -s "$app/Contents/MacOS/haipaki" $out/bin/haipaki
    runHook postInstall
  '';

  meta = {
    description = "Turn Caps Lock into a Hyper key on macOS";
    homepage = "https://github.com/naitokosuke/haipaki";
    platforms = lib.platforms.darwin;
    mainProgram = "haipaki";
  };
}
