{
  lib,
  stdenv,
  swift,
  swiftpm,
  apple-sdk ? null,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "corne-viz";
  version = "1.0.0";

  src = lib.fileset.toSource {
    root = ./..;
    fileset = lib.fileset.unions [
      ../Package.swift
      ../Resources
      ../Sources
      ../Tests
    ];
  };

  nativeBuildInputs = [
    swift
    swiftpm
  ];

  buildInputs = lib.optional (apple-sdk != null) apple-sdk;

  env = {
    MACOSX_DEPLOYMENT_TARGET = "13.0";
  };

  configurePhase = ''
    runHook preConfigure
    export HOME="$TMPDIR"
    runHook postConfigure
  '';

  buildPhase = ''
    runHook preBuild
    swift build -c release --disable-sandbox -j "$NIX_BUILD_CORES" --product CorneViz
    swift build -c release --disable-sandbox -j "$NIX_BUILD_CORES" --product CorneVizTests
    runHook postBuild
  '';

  doCheck = true;

  checkPhase = ''
    runHook preCheck
    binPath="$(swift build -c release --disable-sandbox --show-bin-path)"
    "$binPath/CorneVizTests"
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall

    binPath="$(swift build -c release --disable-sandbox --show-bin-path)"
    appDir="$out/Applications/CorneViz.app"

    mkdir -p "$appDir/Contents/MacOS" "$appDir/Contents/Resources" "$out/bin"
    cp "$binPath/CorneViz" "$appDir/Contents/MacOS/CorneViz"
    cp Resources/AppIcon.icns "$appDir/Contents/Resources/AppIcon.icns"

    cat > "$appDir/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>CorneViz</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.corneviz.hud</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>CorneViz</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${finalAttrs.version}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

    ln -s "$appDir/Contents/MacOS/CorneViz" "$out/bin/corne-viz"

    runHook postInstall
  '';

  meta = {
    description = "Zero-flash floating macOS layer HUD for Corne v4 and Vial/VIA QMK keyboards";
    homepage = "https://github.com/ryanswrt/corne-viz";
    license = lib.licenses.mit;
    platforms = lib.platforms.darwin;
    mainProgram = "corne-viz";
  };
})
