#!/bin/zsh
# 配る形の KoeSama.app を作る。エンジン（koesama-engine）と部品（mlx.metallib、読みの辞書）を .app の中に入れ、中身を全部署名する。
# モデルは入れない。日本語の音声認識モデルも、初めての起動で exhiro/Haas-ja-v1.0-mlx から取得する（0.7.0 から）。
# 利用者のデータ（単語帳、記録、取得したモデル、ログ）は ~/Library/Application Support/KoeSama/ に置かれる。
#
#   ./app/make-dist.sh                 dist/KoeSama.app を作る（作るだけで、起動はしない）
#
# 署名（環境変数 KOESAMA_SIGN_ID）:
#   未指定        自作の証明書「haas2me local signing」があればそれ、無ければその場かぎりの署名（自分の Mac で試す用）
#   "Developer ID Application: 名前 (TEAMID)"  配る用。hardened runtime と時刻の印を付ける。公証は別に行う（README）
# 識別子（KOESAMA_BUNDLE_ID）: 既定は com.exhiro.koesama（開発の形の haas2me-app とは別のアプリとして扱われる）
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
dist="$root/dist"
out="$dist/KoeSama.app"
bundle_id="${KOESAMA_BUNDLE_ID:-com.exhiro.koesama}"
version="$(sed -n 's/^version = "\(.*\)"/\1/p' "$root/pyproject.toml" | head -1)"
[[ -n "$version" ]] || { echo "pyproject.toml から版を読めません" >&2; exit 1; }

# 1. アプリ本体
cd "$here"
# 作った Mac のフォルダの名前を、実行ファイルに残さない（ソースの場所を「.」に置き換える）
swift build -c release -Xswiftc -file-prefix-map -Xswiftc "$root=."
binary="$here/.build/release/haas2me-app"

mkdir -p "$dist"
[[ ! -e "$out" ]] || rm -rf "$dist/KoeSama.app"
contents="$out/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$resources"
cp "$binary" "$contents/MacOS/haas2me-app"
strip -S "$contents/MacOS/haas2me-app"  # デバッグ用の記録（作った時のファイルの場所が入る）を除く

# アイコン
work="$(mktemp -d)"
[[ -f "$root/engine/.deps/fonts/KleeOne-SemiBold.ttf" ]] || { echo "書体 Klee One がありません。先に ./tools/swift-deps.sh を実行してください" >&2; exit 1; }
KOESAMA_FONT="$root/engine/.deps/fonts/KleeOne-SemiBold.ttf" "$binary" --makeicon "$work/icon.png"
mkdir "$work/AppIcon.iconset"
for size in 16 32 128 256 512; do
    sips -z $size $size "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}.png" > /dev/null
    sips -z $((size * 2)) $((size * 2)) "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" > /dev/null
done
iconutil -c icns "$work/AppIcon.iconset" -o "$resources/AppIcon.icns"

cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>KoeSama</string>
    <key>CFBundleDisplayName</key><string>KoeSama</string>
    <key>CFBundleExecutable</key><string>haas2me-app</string>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSArchitecturePriority</key><array><string>arm64</string></array>
    <key>LSUIElement</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>話した言葉を文字にするために、マイクを使います。音声はこの Mac の外へ送りません。</string>
    <key>NSAudioCaptureUsageDescription</key><string>会議や面談を録音する時に、相手の声（この Mac から出る音）を録ります。音声はこの Mac の外へ送りません。</string>
    <key>NSHumanReadableCopyright</key><string>Apache License 2.0</string>
</dict>
</plist>
PLIST
plutil -lint "$contents/Info.plist" > /dev/null

# 2. エンジン（Swift。engine/build.sh が、作った Mac の場所を残さずに作る）
"$root/engine/build.sh" release
engine="$resources/engine"
mkdir -p "$engine/metallib" "$engine/sudachidict"
cp "$root/engine/.build/release/koesama-engine" "$engine/koesama-engine"
strip -S "$engine/koesama-engine"
# 作る Mac の Command Line Tools の場所を、探す先から外す。代わりに Span の互換の部品（Swift の実行時の部品、
# macOS 26 より前の Mac で要る）をエンジンの隣に置く（@loader_path で見つかる）
for rp in $(otool -l "$engine/koesama-engine" | awk '/LC_RPATH/{f=1} f&&/ path /{print $2; f=0}'); do
    [[ "$rp" == /usr/lib/swift || "$rp" == @loader_path ]] || install_name_tool -delete_rpath "$rp" "$engine/koesama-engine"
done
span="$(xcrun --find swift | xargs dirname)/../lib/swift-6.2/macosx/libswiftCompatibilitySpan.dylib"
[[ -f "$span" ]] || span="$(dirname "$(xcrun --find swift)")/../lib/swift-6.2/macosx/libswiftCompatibilitySpan.dylib"
[[ -f "$span" ]] || { echo "libswiftCompatibilitySpan.dylib が見つかりません" >&2; exit 1; }
cp "$span" "$engine/"
# Metal の部品（mlx-metal 0.32.5 の作り置き）。macOS 14〜25・26・27以降 の3つを入れ、エンジンが Mac に合うものを選ぶ
for os in 14 26 27; do
    mkdir -p "$engine/metallib/macos$os"
    cp "$root/engine/.deps/metallib/macos$os/mlx.metallib" "$engine/metallib/macos$os/"
done
# 声かどうかの判定（Silero VAD v6.3、MIT）の重み
mkdir -p "$engine/silero"
cp "$root/engine/.deps/silero/silero_vad_16k.bin" "$root/engine/.deps/silero/LICENSE" "$engine/silero/"
# 読みの辞書（SudachiDict full）
cp "$root/engine/.deps/sudachidict/system.dic" "$root/engine/.deps/sudachidict/LEGAL" "$root/engine/.deps/sudachidict/LICENSE-2.0.txt" "$engine/sudachidict/"

# 5. 初めての起動で置くひな形と、ライセンス
mkdir -p "$resources/templates" "$resources/licenses"
# ひな形は public/ のもの。公開用のフォルダ（export-public.sh で作ったもの）では、直下のものがもう public/ のもの
templates="$root/public"; [[ -d "$templates" ]] || templates="$root"
cp "$templates/vocab.txt" "$templates/commands.txt" "$templates/models.txt" "$resources/templates/"
# 「声さま」の字の書体 Klee One（SIL OFL 1.1）: アプリが起動の時に、このアプリの中だけに登録する。ライセンス文も一緒に
mkdir -p "$resources/fonts"
cp "$root/engine/.deps/fonts/KleeOne-SemiBold.ttf" "$root/engine/.deps/fonts/OFL.txt" "$resources/fonts/"
cp "$root/LICENSE" "$root/NOTICE" "$root/THIRD_PARTY.md" "$resources/licenses/"
cp "$root/third_party/haas-ja-local/LICENSE" "$resources/licenses/haas-ja-local-LICENSE"
cp "$root/third_party/haas-ja-local/NOTICE" "$resources/licenses/haas-ja-local-NOTICE"
# 部品のライセンス文: Swift の部品（mlx-swift、mlx-swift-lm、swift-transformers ほか）と Rust の部品（sudachi.rs ほか）
"$root/tools/third-party-licenses.sh" "$resources/licenses/third_party"

# 作った Mac の場所（ホームフォルダ）が、どこにも残っていないことを確かめる
leaks="$(grep -rl -a -F "$HOME/" "$out" || true)"
if [[ -n "$leaks" ]]; then
    echo "作った Mac の場所が残っています:" >&2
    echo "$leaks" | head -20 >&2
    exit 1
fi

# 6. 署名（内側から順に）
sign_id="${KOESAMA_SIGN_ID:-}"
if [[ -z "$sign_id" ]]; then
    if security find-identity -p codesigning | grep -q "haas2me local signing"; then sign_id="haas2me local signing"; else sign_id="-"; fi
fi
sign_flags=()
if [[ "$sign_id" == Developer\ ID* ]]; then
    sign_flags=(--options runtime --timestamp)
fi
cat > "$work/app.entitlements" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.device.audio-input</key><true/>
</dict>
</plist>
EOF
# Mach-O（エンジンと .dylib）を全部署名する
find "$resources" -type f \( -name '*.so' -o -name '*.dylib' -o -perm -u+x \) -print0 | while IFS= read -r -d '' file; do
    if file -b "$file" | grep -q 'Mach-O'; then
        codesign --force --sign "$sign_id" "${sign_flags[@]}" "$file"
    fi
done
codesign --force --sign "$sign_id" "${sign_flags[@]}" --entitlements "$work/app.entitlements" "$out"
codesign --verify --deep --strict "$out"
rm -rf "$work"

echo "署名: $sign_id"
echo "できました: $out（$version、$(du -sh "$out" | cut -f1)）"
echo "起動はしていません。開発の形の KoeSama と同時に動かすと、録音と入力が二重になります"
