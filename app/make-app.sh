#!/bin/zsh
# KoeSama.app を作る（自分の Mac で使う用。アプリの名前は KoeSama、プロジェクトの名前は haas2me）。ダブルクリックで起動できる形に包むだけで、
# エンジン（engine/ で作る koesama-engine）と部品（engine/.deps）とモデルは、このプロジェクトのフォルダのものを使う。他の Mac では動かない。
#   ./app/make-app.sh            プロジェクトの直下に KoeSama.app を作る
set -euo pipefail
here="${0:A:h}"
root="${here:h}"
out="$root/KoeSama.app"
# 版は pyproject.toml の1か所で決める
version="$(sed -n 's/^version = "\(.*\)"/\1/p' "$root/pyproject.toml" | head -1)"
[[ -n "$version" ]] || { echo "pyproject.toml から版を読めません" >&2; exit 1; }

# エンジン（部品が無ければ先に ./tools/swift-deps.sh）
"$root/engine/build.sh" release

cd "$here"
swift build -c release
binary="$here/.build/release/haas2me-app"

rm -rf "$out"
# 名前を変える前の生成物（haas2me.app）が残っていたら消す。同じ識別子のアプリが2つあると、許可やログイン項目が紛らわしい
rm -rf "$root/haas2me.app"
mkdir -p "$out/Contents/MacOS"
cp "$binary" "$out/Contents/MacOS/haas2me-app"
# アイコン: アプリ自身に描かせた 1024px の絵から、各サイズを作って .icns にまとめる
mkdir -p "$out/Contents/Resources"
work="$(mktemp -d)"
[[ -f "$root/engine/.deps/fonts/KleeOne-SemiBold.ttf" ]] || { echo "書体 Klee One がありません。先に ./tools/swift-deps.sh を実行してください" >&2; exit 1; }
KOESAMA_FONT="$root/engine/.deps/fonts/KleeOne-SemiBold.ttf" "$binary" --makeicon "$work/icon.png"
mkdir "$work/AppIcon.iconset"
for size in 16 32 128 256 512; do
    sips -z $size $size "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}.png" > /dev/null
    sips -z $((size * 2)) $((size * 2)) "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" > /dev/null
done
iconutil -c icns "$work/AppIcon.iconset" -o "$out/Contents/Resources/AppIcon.icns"
rm -rf "$work"

cat > "$out/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>KoeSama</string>
    <key>CFBundleDisplayName</key><string>KoeSama</string>
    <key>CFBundleExecutable</key><string>haas2me-app</string>
    <!-- 識別子は haas2me-app のまま変えない: 設定（UserDefaults）と Mac の許可を引き継ぐ -->
    <key>CFBundleIdentifier</key><string>haas2me-app</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <!-- メニューバーだけのアプリ（Dock に出さない） -->
    <key>LSUIElement</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>話した言葉を文字にするために、マイクを使います。音声はこの Mac の外へ送りません。</string>
    <key>NSAudioCaptureUsageDescription</key><string>会議や面談を録音する時に、相手の声（この Mac から出る音）を録ります。音声はこの Mac の外へ送りません。</string>
    <key>Haas2meRoot</key><string>$root</string>
</dict>
</plist>
PLIST
plutil -lint "$out/Contents/Info.plist" > /dev/null
# 署名: make-cert.sh で作った自作の証明書があれば、それで署名する（作り直しても許可が残る）。
# 無ければその場かぎりの署名（作り直すたびに、マイクとアクセシビリティの許可を入れ直すことになる）
if security find-identity -p codesigning | grep -q "haas2me local signing"; then
    codesign --force --sign "haas2me local signing" "$out"
    echo "署名: haas2me local signing"
else
    codesign --force --sign - "$out"
    echo "署名: その場かぎり（許可の入れ直しを無くすには ./app/make-cert.sh）"
fi
codesign --verify "$out"
echo "できました: $out（$version）"
