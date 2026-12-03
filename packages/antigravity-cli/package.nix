{
  autoPatchelfHook,
  fetchurl,
  lib,
  stdenv,
  versionCheckHook,
  writableTmpDirAsHomeHook,
}:
let
  sources = builtins.fromJSON (builtins.readFile ./sources.json);
  source =
    sources.platforms.${stdenv.hostPlatform.system}
      or (throw "antigravity-cli: unsupported system ${stdenv.hostPlatform.system}");
in
stdenv.mkDerivation {
  pname = "antigravity-cli";
  inherit (source) version;

  src = fetchurl { inherit (source) url hash; };

  dontStrip = true;
  sourceRoot = ".";

  nativeBuildInputs = [ autoPatchelfHook ];

  installPhase = ''
    runHook preInstall
    install -Dm755 antigravity "$out/bin/agy"
    runHook postInstall
  '';

  nativeInstallCheckInputs = [
    versionCheckHook
    writableTmpDirAsHomeHook
  ];
  doInstallCheck = true;

  meta = {
    description = "Google's agentic coding CLI";
    homepage = "https://antigravity.google";
    license = lib.licenses.unfree;
    mainProgram = "agy";
    platforms = builtins.attrNames sources.platforms;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
