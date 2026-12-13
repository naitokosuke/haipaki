{
  lib,
  runCommand,
  bash,
  gnugrep,
  coreutils,
  jre_headless,
  tlaplus,
}:

# Model-checks spec/ with TLC (see spec/check.sh). The results are kept in
# the output.
runCommand "haipaki-spec-check"
  {
    src = lib.fileset.toSource {
      root = ../spec;
      fileset = lib.fileset.unions [
        ../spec/Haipaki.tla
        ../spec/MC.tla
        ../spec/MC_Hardened.cfg
        ../spec/MC_HardenedLarge.cfg
        ../spec/check.sh
      ];
    };
    nativeBuildInputs = [
      bash
      gnugrep
      coreutils
      jre_headless
    ];
    TLA2TOOLS_JAR = "${tlaplus}/share/java/tla2tools.jar";
  }
  ''
    cp -r $src spec
    chmod -R u+w spec
    bash spec/check.sh
    cp -r spec/results $out
  ''
