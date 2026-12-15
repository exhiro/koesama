#!/bin/zsh
# エンジン（engine/）に組み込んだ部品のライセンス文を、1つのフォルダに集める（配る形のアプリに入れる）。
#   ./tools/third-party-licenses.sh <出力先>
# - swift/<名前>/ … SwiftPM の部品（engine/.build/checkouts）と mlx-swift・mlx-swift-lm とその中の MLX・mlx-c
# - rust/<名前-版>/ … Sudachi（sudachi.rs）とその部品（cargo metadata の一覧のとおり）
# - ported/ … 計算の手順を写したもの（numpy、parakeet-mlx、mlx-lm）と、そのまま入れた pocketfft
# 通信しない（取ってある部品を見るだけ）
set -euo pipefail
root="${0:A:h:h}"
out="${1:?出力先を指定してください}"
rm -rf "$out"; mkdir -p "$out/swift" "$out/rust" "$out/ported"
copy_licenses() {  # 元のフォルダ 出力先
    local src=$1 dst=$2 found=0
    mkdir -p "$dst"
    while IFS= read -r f; do
        cp "$f" "$dst/"; found=1
    done < <(find "$src" -maxdepth 1 -type f \( -iname 'licen[cs]e*' -o -iname 'copying*' -o -iname 'notice*' -o -iname 'copyright*' -o -iname 'legal*' \))
    (( found )) || { echo "ライセンス文が見つかりません: $src" >&2; exit 1; }
}
deps="$root/engine/.deps"
copy_licenses "$deps/mlx-swift" "$out/swift/mlx-swift"
copy_licenses "$deps/mlx-swift/Source/Cmlx/mlx" "$out/swift/mlx"
copy_licenses "$deps/mlx-swift/Source/Cmlx/mlx-c" "$out/swift/mlx-c"
for v in fmt json metal-cpp; do copy_licenses "$deps/mlx-swift/Source/Cmlx/$v" "$out/swift/mlx-swift-vendor-$v"; done
copy_licenses "$deps/mlx-swift-lm" "$out/swift/mlx-swift-lm"
copy_licenses "$deps/silero" "$out/ported/silero-vad"  # 重み（silero_vad_16k.bin）と計算の手順（VoiceDetector.swift）
for dir in "$root"/engine/.build/checkouts/*(/); do
    copy_licenses "$dir" "$out/swift/${dir:t}"
done
cargo="${CARGO:-$HOME/.cargo/bin/cargo}"
(cd "$root/engine/sudachi" && "$cargo" metadata --format-version 1 --locked) | /usr/bin/python3 -I -c '
import json, sys
for p in json.load(sys.stdin)["packages"]:
    if p["name"] != "kotodama-sudachi":
        print(p["name"] + "-" + p["version"], p["manifest_path"].rsplit("/", 1)[0], sep="\t")
' | while IFS=$'\t' read -r name dir; do
    # ワークスペースの中の部品（sudachi.rs など）は、ライセンス文がリポジトリの一番上にある
    if [[ -z "$(find "$dir" -maxdepth 1 -type f -iname 'licen[cs]e*')" ]] && [[ -n "$(find "${dir:h}" -maxdepth 1 -type f -iname 'licen[cs]e*')" ]]; then
        dir="${dir:h}"
    fi
    copy_licenses "$dir" "$out/rust/$name"
done
cp "$root/engine/licenses/"* "$out/ported/"
cp "$root/engine/Sources/CPocketFFT/LICENSE.md" "$out/ported/pocketfft-LICENSE.md"
echo "ライセンス文: swift $(/bin/ls "$out/swift" | wc -l | tr -d ' ')、rust $(/bin/ls "$out/rust" | wc -l | tr -d ' ')（$out）"
