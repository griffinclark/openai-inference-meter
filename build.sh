#!/bin/zsh
set -eu

if [[ $# -ne 1 || "$1" != /* || "$1" != *.app || -e "$1" || -L "$1" || ! -d "${1:h}" ]]; then
    print -u2 'Usage: zsh build.sh "/absolute/path/to/OpenAI Inference Meter.app"'
    print -u2 'The destination must be new and its parent directory must exist.'
    exit 64
fi

root=${0:A:h}
destination=$1
staging=$(/usr/bin/mktemp -d "${destination:h}/.openai-inference-meter.XXXXXXXX")
trap '/bin/rm -rf -- "$staging"' EXIT

bundle="$staging/${destination:t}"
resources="$bundle/Contents/Resources"
executable="$bundle/Contents/MacOS/OpenAIInferenceMeter"
iconset="$staging/AppIcon.iconset"

/bin/mkdir -p "$bundle/Contents/MacOS" "$resources" "$iconset"
/bin/cp "$root/Sources/Info.plist" "$bundle/Contents/Info.plist"

for size in 16 32 128 256 512; do
    /usr/bin/sips -z "$size" "$size" "$root/Assets/app-icon.png" \
        --out "$iconset/icon_${size}x${size}.png" >/dev/null
    pixels=$((size * 2))
    /usr/bin/sips -z "$pixels" "$pixels" "$root/Assets/app-icon.png" \
        --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$iconset" -o "$resources/OpenAIInferenceMeter.icns"

compile() {
    /usr/bin/swiftc -O -swift-version 6 -warnings-as-errors -target "$1-apple-macosx14.0" "$root"/Sources/*.swift -o "$2"
}
if [[ ${OPENAI_INFERENCE_METER_UNIVERSAL:-0} == 1 ]]; then
    compile arm64 "$staging/arm64"
    compile x86_64 "$staging/x86_64"
    /usr/bin/lipo -create "$staging/arm64" "$staging/x86_64" -output "$executable"
else
    compile "$(/usr/bin/uname -m)" "$executable"
fi

/usr/bin/codesign --sign - --timestamp=none "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
/bin/mv -n "$bundle" "${destination:h}/"
if [[ -e "$bundle" ]]; then
    print -u2 'The destination appeared during the build. Choose a new output path.'
    exit 73
fi
