#!/bin/zsh
# Draws the DBA Companion logo (tool/make_logo.swift) and writes the app icons of every platform
# and the logo the app shows itself. Run from flutter_app/:  tool/make_icons.sh
set -e
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
swift tool/make_logo.swift "$tmp" >/dev/null
sq="$tmp/logo_square.png"
rd="$tmp/logo_rounded.png"

resize() { sips -z "$2" "$2" "$1" --out "$3" >/dev/null; }

# iOS: full-bleed, without alpha (App Store Connect refuses icons with an alpha channel)
sips -s format jpeg -s formatOptions 100 "$sq" --out "$tmp/flat.jpg" >/dev/null
sips -s format png "$tmp/flat.jpg" --out "$tmp/flat.png" >/dev/null
ios=ios/Runner/Assets.xcassets/AppIcon.appiconset
for f in $ios/Icon-App-*.png; do
  name=${f:t}
  pt=${${name#Icon-App-}%%x*}
  scale=${${name##*@}%x.png}
  px=$(python3 -c "print(round($pt*$scale))")
  resize "$tmp/flat.png" $px "$f"
done

# Mac: rounded with margin
mac=macos/Runner/Assets.xcassets/AppIcon.appiconset
for px in 16 32 64 128 256 512 1024; do resize "$rd" $px "$mac/app_icon_$px.png"; done

# Android (legacy launcher icons): full-bleed
for pair in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do
  resize "$sq" ${pair#*:} android/app/src/main/res/mipmap-${pair%:*}/ic_launcher.png
done

# Windows: an .ico holding PNGs
for px in 16 24 32 48 64 128 256; do resize "$rd" $px "$tmp/w$px.png"; done
python3 - "$tmp" windows/runner/resources/app_icon.ico <<'EOF'
import struct, sys
tmp, out = sys.argv[1], sys.argv[2]
sizes = [16, 24, 32, 48, 64, 128, 256]
blobs = [open(f'{tmp}/w{s}.png', 'rb').read() for s in sizes]
head = struct.pack('<HHH', 0, 1, len(sizes))
offset = 6 + 16 * len(sizes)
entries = b''
for s, b in zip(sizes, blobs):
    entries += struct.pack('<BBBBHHII', s % 256, s % 256, 0, 0, 1, 32, len(b), offset)
    offset += len(b)
open(out, 'wb').write(head + entries + b''.join(blobs))
EOF

# inside the app (sidebar): the full-bleed square, rounded by the app
mkdir -p assets/brand
resize "$sq" 256 assets/brand/logo.png
rm -rf "$tmp"
echo "icons written"
