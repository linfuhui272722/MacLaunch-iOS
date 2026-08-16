#!/usr/bin/env bash
# Cross-compile MacLaunch-iOS to an arm64 IPA on Linux (Debian 13 x86_64),
# using only open-source toolchains (no Xcode / Apple closed toolchain).
#
# Required toolchains (set TOOLCHAINS_DIR / SDK_DIR env to override defaults):
#   - kabiroberai/swift-toolchain-linux v2.3.0 (Swift 5.8) cross front-end
#   - L1ghtmann iOSToolchain (clang-13 + ld64 + ldid)
#   - theos/sdks iPhoneOS16.5.sdk
# See README.md "Linux 交叉编译" section for setup instructions.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLCHAINS_DIR="${TOOLCHAINS_DIR:-/workspace/toolchains/linux}"
SDK_DIR="${SDK_DIR:-/workspace/toolchains/sdks-repo/iPhoneOS16.5.sdk}"

TC="$TOOLCHAINS_DIR"
SWIFT="$TC/iphone/bin/swift-frontend"
CLANG="$TC/iphone/bin/clang"
LD="$TC/iphone/bin/ld"
SDK="$SDK_DIR"
RESOURCE_DIR="$TC/iphone/lib/swift"
SRC="$HERE/MacLaunch-iOS"
BUILD="${BUILD_DIR:-$HERE/build}"
APPNAME=MacLaunch
BUNDLE_ID=com.maclaunch.launcher
TARGET=arm64-apple-ios15.0

rm -rf "$BUILD"
mkdir -p "$BUILD/obj" "$BUILD/Payload/$APPNAME.app"

# Generate flat AppIcon PNGs (no actool/PIL available on Linux).
python3 $HERE/gen_png.py 1024 1024 "#3A5BFF" "$BUILD/AppIcon.png"
python3 $HERE/gen_png.py 120 120 "#3A5BFF" "$BUILD/AppIcon60.png"

mapfile -t SOURCES < <(find "$SRC" -name '*.swift' | sort)

SWIFT_FLAGS=(
  -target "$TARGET"
  -sdk "$SDK"
  -resource-dir "$RESOURCE_DIR"
  -O -whole-module-optimization
  -module-name "$APPNAME"
  -c
  -parse-as-library
  -o "$BUILD/obj/$APPNAME.o"
)

echo "==> Compiling ${#SOURCES[@]} Swift files (whole-module)..."
"$SWIFT" "${SWIFT_FLAGS[@]}" "${SOURCES[@]}"
ec=$?
echo "compile exit: $ec"
ls -la "$BUILD/obj/$APPNAME.o" 2>/dev/null
if [ $ec -ne 0 ]; then echo "COMPILE FAILED"; return 1 2>/dev/null || exit 1; fi

# ---- Link via ld64 directly ----
echo "==> Linking executable..."
APPDIR="$BUILD/Payload/$APPNAME.app"
EXEC="$APPDIR/$APPNAME"

FRAMEWORKS="$SDK/System/Library/Frameworks"
SWIFTLIB="$SDK/usr/lib/swift"
RUNTIMELIBS="$RESOURCE_DIR/iphoneos"

# Frameworks (linked as .tbd via -framework, resolved through -F)
FRAMEWORK_LIST=(UIKit SwiftUI Combine Foundation QuartzCore CoreFoundation CoreGraphics CoreData CoreText)

# Swift runtime overlay libraries (link against their .tbd via -l)
SWIFT_LIBS=(swiftCore swiftDarwin swiftDispatch swiftFoundation swiftObjectiveC
            swiftQuartzCore swiftUIKit swiftCoreFoundation swiftCoreGraphics
            swiftCoreImage swiftCoreLocation swiftCoreData swiftFileProvider
            swift_Concurrency)
# Note: libswift_StringProcessing.dylib (Regex) is iOS 16+ only and absent on
# iOS 15 systems; referencing it makes dyld abort on launch. Code does not use
# Regex, so it is intentionally NOT linked.

CLANGRT="$TC/iphone/lib/clang/13.0.0/lib/darwin/libclang_rt.ios.a"

LINK_ARGS=(
  -arch arm64
  -platform_version ios 15.0 16.5
  -syslibroot "$SDK"
  -execute
  -o "$EXEC"
  "$BUILD/obj/$APPNAME.o"
  -L "$SDK/usr/lib"
  -L "$SWIFTLIB"
  -L "$RUNTIMELIBS"
  -F "$FRAMEWORKS"
  -rpath /usr/lib/swift
  -rpath /usr/lib
  -rpath @executable_path/Frameworks
  -lSystem
  -framework UIKit -framework SwiftUI -framework Combine
  -framework Foundation -framework QuartzCore
  -framework CoreFoundation -framework CoreGraphics
  -framework CoreData -framework CoreText
  -demangle
)

# Add -lswift* libs
for lib in "${SWIFT_LIBS[@]}"; do
  LINK_ARGS+=(-l"$lib")
done

# Compatibility back-deploy libraries (static) for older iOS runtimes, plus
# clang_rt which provides ___isPlatformVersionAtLeast.
COMPAT_ARCHIVES=(
  "$RUNTIMELIBS/libswiftCompatibility50.a"
  "$RUNTIMELIBS/libswiftCompatibility51.a"
  "$RUNTIMELIBS/libswiftCompatibility56.a"
  "$RUNTIMELIBS/libswiftCompatibilityDynamicReplacements.a"
  "$RUNTIMELIBS/libswiftCompatibilityConcurrency.a"
  "$CLANGRT"
)

echo "Running ld64..."
"$LD" "${LINK_ARGS[@]}" "${COMPAT_ARCHIVES[@]}"
ec=$?
echo "link exit: $ec"
ls -la "$EXEC" 2>/dev/null
if [ $ec -ne 0 ]; then echo "LINK FAILED"; return 1 2>/dev/null || exit 1; fi

# ---- Bundle assembly ----
echo "==> Assembling .app bundle..."
ENTITLEMENTS="$SRC/$APPNAME.entitlements"

cp "$SRC/Info.plist" "$APPDIR/Info.plist"

# Flat icon PNGs (no actool on Linux): provide AppIcon icons directly.
cp $BUILD/AppIcon.png "$APPDIR/AppIcon.png"
mkdir -p "$APPDIR/AppIcon.appiconset"
cp $BUILD/AppIcon.png "$APPDIR/AppIcon.appiconset/AppIcon.png"
cp $BUILD/AppIcon60.png "$APPDIR/AppIcon60@2x.png"

# Stub the named launcher-icon images referenced via UIImage(named:) so
# icon-switching code finds *something* (best-effort; falls back to nil safely).
for name in LauncherIconSoftColor LauncherIconMinimal LauncherIconGlass; do
  cp $BUILD/AppIcon.png "$APPDIR/$name.png"
done

# actool is unavailable on Linux, so the asset catalog cannot be compiled to
# Assets.car; record it as a loose placeholder instead.
mkdir -p "$APPDIR/Assets.car.placeholder"
cp "$SRC/Assets.xcassets/Contents.json" "$APPDIR/Assets.car.placeholder/Contents.json" 2>/dev/null || true

# ---- Embed libswift_Concurrency.dylib (Swift back-deployment) ----
# iOS 15 does not reliably ship libswift_Concurrency.dylib in /usr/lib/swift,
# so embed the toolchain's real 5.5 build and rewrite the app's load command
# to @rpath so dyld resolves it from the bundled Frameworks dir first.
CONCURRENCY_DYLIB_SRC="$TC/iphone/lib/swift-5.5/iphoneos/libswift_Concurrency.dylib"
if [ -f "$CONCURRENCY_DYLIB_SRC" ]; then
  mkdir -p "$APPDIR/Frameworks"
  cp "$CONCURRENCY_DYLIB_SRC" "$APPDIR/Frameworks/libswift_Concurrency.dylib"
  INSTALL_NAME_TOOL="$TC/iphone/bin/install_name_tool"
  "$INSTALL_NAME_TOOL" -id "@rpath/libswift_Concurrency.dylib" \
    "$APPDIR/Frameworks/libswift_Concurrency.dylib" 2>/dev/null || true
  "$INSTALL_NAME_TOOL" -change \
    "/usr/lib/swift/libswift_Concurrency.dylib" "@rpath/libswift_Concurrency.dylib" \
    "$EXEC" 2>/dev/null || true
  echo "embedded libswift_Concurrency.dylib"
fi

# ---- Codesign (ad-hoc) with entitlements via ldid ----
echo "==> Signing with ldid (ad-hoc + entitlements)..."
LDID="$TC/iphone/bin/ldid"
# Sign embedded dylib first (cryptid=0), then the main executable.
[ -f "$APPDIR/Frameworks/libswift_Concurrency.dylib" ] && \
  "$LDID" -S "$APPDIR/Frameworks/libswift_Concurrency.dylib"
"$LDID" -S"$ENTITLEMENTS" "$EXEC"
ec=$?
echo "ldid exit: $ec"
if [ $ec -ne 0 ]; then echo "SIGN FAILED"; return 1 2>/dev/null || exit 1; fi

# Verify entitlements embedded.
"$LDID" -e "$EXEC" 2>/dev/null | grep -iE "platform-application|no-container" | head

# ---- Package IPA ----
echo "==> Packaging IPA..."
IPA="$BUILD/$APPNAME.ipa"
python3 - "$BUILD" "$APPNAME" "$IPA" <<'PYEOF'
import sys, os, zipfile
build, appname, ipa = sys.argv[1], sys.argv[2], sys.argv[3]
payload_dir = os.path.join(build, "Payload")
app_dir = os.path.join(payload_dir, f"{appname}.app")
with zipfile.ZipFile(ipa, "w", zipfile.ZIP_DEFLATED) as z:
    for root, dirs, files in os.walk(payload_dir):
        for fn in files:
            full = os.path.join(root, fn)
            arc = os.path.relpath(full, build)
            z.write(full, arc)
print(f"IPA written: {ipa} ({os.path.getsize(ipa)} bytes)")
print("contents:")
with zipfile.ZipFile(ipa) as z:
    for n in z.namelist():
        print(" ", n)
PYEOF
ec=$?
echo "package exit: $ec"
ls -la "$IPA" 2>/dev/null
echo "==> DONE"
