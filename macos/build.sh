#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
icons="../design/icons"
out=".build/Paws.app"
signing_identity=${PAWS_SIGN_IDENTITY:-}
if [[ -z "$signing_identity" ]]; then
    # Reuse the local Apple Development identity when there is exactly one.
    # Its designated requirement stays stable as the executable changes.
    signing_identity=$(security find-identity -v -p codesigning | awk '/"Apple Development:/ {ids[$2]=1} END {if (length(ids)==1) for (id in ids) print id}')
fi
if [[ -z "$signing_identity" ]]; then
    signing_identity=-
    echo "Using ad-hoc signing. Set PAWS_SIGN_IDENTITY to keep permissions across rebuilds."
fi
mkdir -p .build
work=$(mktemp -d .build/package.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
setdir="$work/Paws.iconset"
mkdir "$setdir"
for n in 16 32 128 256 512; do
    sips -z "$n" "$n" "$icons/high-five/white.png" --out "$setdir/icon_${n}x${n}.png" >/dev/null
    sips -z "$((2*n))" "$((2*n))" "$icons/high-five/white.png" --out "$setdir/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$setdir" -o "$work/Paws.icns"
swift build -c release -j 2
bin=$(swift build -c release --show-bin-path)
app="$work/Paws.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
plutil -lint Info.plist
cp Info.plist "$app/Contents/"
cp woof.py "$app/Contents/Resources/"
cp "$bin/Paws" "$app/Contents/MacOS/"
cp "$work/Paws.icns" "$app/Contents/Resources/"
cp "$icons/marks/02-high-five.png" "$app/Contents/Resources/HighFive.png"
codesign --force --timestamp=none --sign "$signing_identity" "$app"
codesign --verify --strict "$app"
cp "$work/Paws.icns" "$icons/high-five/Paws.icns"
rm -rf "$out"
mv "$app" "$out"
echo "Built $PWD/$out"
