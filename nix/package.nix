{
  lib,
  stdenv,
  swift,
  swiftpm,
}:

# Builds haipaki.app. The binary is signed ad hoc by the linker, so macOS asks
# for Accessibility again after each new build. On Linux it builds only the
# command line, which can check a config but not run the event tap; the
# flake's checks use it for that.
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
  ''
  + (
    if stdenv.hostPlatform.isDarwin then
      ''
        app=$out/Applications/haipaki.app
        install -D -m 755 "$(swiftpmBinPath)/haipaki" "$app/Contents/MacOS/haipaki"
        install -D -m 644 Resources/Info.plist "$app/Contents/Info.plist"
        mkdir -p $out/bin
        ln -s "$app/Contents/MacOS/haipaki" $out/bin/haipaki
      ''
    else
      ''
        install -D -m 755 "$(swiftpmBinPath)/haipaki" $out/bin/haipaki
      ''
  )
  + ''
    runHook postInstall
  '';

  meta = {
    description = "Turn Caps Lock into a Hyper key on macOS";
    homepage = "https://github.com/naitokosuke/haipaki";
    platforms = lib.platforms.darwin ++ lib.platforms.linux;
    mainProgram = "haipaki";
  };
}
