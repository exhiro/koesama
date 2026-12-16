#!/bin/zsh
# Swift のエンジン（engine/）が使う部品を、版を固定して engine/.deps/ に取ってくる。ビルドの前に1回（版を変えた時はもう1回）。
#   ./tools/swift-deps.sh
#
# - mlx-swift（MIT、ml-explore）と mlx-swift-lm（MIT、ml-explore）: タグの版を、コミットまで確かめて取る
#   Xcode の無い Mac（Command Line Tools だけ）には Metal のコンパイラが無いので、mlx-swift の .metal のビルドを外す。
#   その代わりに、同じ版の MLX の Python 版（mlx-metal、PyPI）に入っている作り済みの mlx.metallib を使う
# - mlx.metallib: mlx-metal の wheel を SHA-256 を確かめて取り、中の1ファイルだけを出す。macOS の版ごとに作りが違う
# - 読みの辞書 SudachiDict（full、Apache-2.0、Works Applications）: Python 版と同じ版。zip の中の辞書を SHA-256 で確かめる
#   （.venv に同じものがあれば、取らずにそれを写す）
# - 声かどうかの判定 Silero VAD（MIT）: ONNX を SHA-256 で確かめ、16kHz の重みだけ silero_vad_16k.bin に書き出す
# - 書体 Klee One SemiBold（SIL OFL 1.1、Fontworks）: 「声さま」のアイコンと印の字。コミットを固定し SHA-256 で確かめる
# - Sudachi（sudachi.rs）は cargo が engine/sudachi/Cargo.toml の rev で取る（ここでは取らない）
# 通信するのはこのスクリプト（と cargo、SwiftPM の解決）の実行中だけ。できたアプリは通信しない。
set -euo pipefail
root="${0:A:h:h}"
deps="$root/engine/.deps"
mkdir -p "$deps"

fetch_repo() {  # 名前 URL タグ コミット
    local name=$1 url=$2 tag=$3 commit=$4 dir="$deps/$1"
    if [[ -d "$dir/.git" ]] && [[ "$(git -C "$dir" rev-parse HEAD)" == "$commit" ]]; then
        echo "$name: $tag（取得済み）"
        return
    fi
    rm -rf "$dir"
    git clone -q --depth 1 --branch "$tag" "$url" "$dir"
    local got="$(git -C "$dir" rev-parse HEAD)"
    [[ "$got" == "$commit" ]] || { echo "$name: タグ $tag のコミットが違います（$got）" >&2; rm -rf "$dir"; exit 1; }
    git -C "$dir" submodule update -q --init --depth 1
    echo "$name: $tag"
}

fetch_repo mlx-swift https://github.com/ml-explore/mlx-swift.git 0.33.1 4838dd67987ffb10bfa75005cdf5f8766171d3e8
fetch_repo mlx-swift-lm https://github.com/ml-explore/mlx-swift-lm.git 3.33.0 ca661dc6885f8603e911746838b60d312439a368

# mlx-swift: .metal をビルドしない（作り済みの mlx.metallib を使う）
if ! grep -q '"mlx-generated/metal",' "$deps/mlx-swift/Package.swift"; then
    perl -0pi -e 's|("vendor-README\.md",\n)|$1        "mlx-generated/metal",  // KoeSama: Metal のコンパイラが無くてもビルドできるように外す（tools/swift-deps.sh）\n|' "$deps/mlx-swift/Package.swift"
    grep -q '"mlx-generated/metal",' "$deps/mlx-swift/Package.swift" || { echo "mlx-swift の Package.swift を書き換えられません" >&2; exit 1; }
fi
# Python の MLX（PyPI の配布版）と同じ作りにする。どれも、計算の結果を Python 版と最後の桁まで同じにするため（README の開発メモ）
# - Metal の部品は作り置き（mlx.metallib）を使い、実行時に組み立てない（JIT の pow などは値が違った）
# - C++ は -O3 と NDEBUG（SwiftPM のリリースは -Os）
pkg="$deps/mlx-swift/Package.swift"
if ! grep -q 'KoeSama: Python の配布版と同じく' "$pkg"; then
    perl -0pi -e 's|        "mlx/mlx/backend/metal/nojit_kernels.cpp",\n|        "mlx/mlx/backend/metal/jit_kernels.cpp",  // KoeSama: Python の配布版と同じく、作り置きの部品（mlx.metallib）を使う（tools/swift-deps.sh）\n|' "$pkg"
fi
if ! grep -q 'unsafeFlags(\["-O3"\])' "$pkg"; then
    perl -0pi -e 's/(\.disableWarning\("shorten-64-to-32"\),\n)/$1        .unsafeFlags(["-O3"]),  \/\/ KoeSama: 速さ優先で作る（tools\/swift-deps.sh）\n        .define("NDEBUG"),  \/\/ KoeSama: リリース版の印（tools\/swift-deps.sh）\n/' "$pkg"
fi
for mark in 'KoeSama: Python の配布版と同じく' 'unsafeFlags(\["-O3"\])' 'define("NDEBUG")'; do
    grep -q "$mark" "$pkg" || { echo "mlx-swift の Package.swift を書き換えられません（$mark）" >&2; exit 1; }
done
# mlx-swift-lm: 上の mlx-swift を使う
perl -pi -e 's|\.package\(url: "https://github.com/ml-explore/mlx-swift", \.upToNextMinor\(from: "0\.33\.0"\)\)|.package(path: "../mlx-swift")|' "$deps/mlx-swift-lm/Package.swift"
grep -q '.package(path: "../mlx-swift")' "$deps/mlx-swift-lm/Package.swift" || { echo "mlx-swift-lm の Package.swift を書き換えられません" >&2; exit 1; }

# MLX のコア（C++）の版と、mlx.metallib の版が同じであること
core="$(perl -ne 'print "$1." if /#define MLX_VERSION_(?:MAJOR|MINOR|PATCH) (\d+)/' "$deps/mlx-swift/Source/Cmlx/mlx/mlx/version.h")"
[[ "$core" == "0.32.5." ]] || { echo "MLX のコアの版が想定と違います: $core" >&2; exit 1; }

fetch_metallib() {  # macOS の版 URL SHA-256
    local os=$1 url=$2 sum=$3 out="$deps/metallib/macos$1/mlx.metallib"
    [[ -f "$out" ]] && { echo "mlx.metallib（macOS $os 用）: 取得済み"; return; }
    mkdir -p "${out:h}"
    local wheel="$deps/metallib/macos$os.whl"
    curl -fsSL --proto '=https' -o "$wheel" "$url"
    [[ "$(shasum -a 256 "$wheel" | cut -d' ' -f1)" == "$sum" ]] || { echo "mlx-metal（macOS $os）の SHA-256 が違います" >&2; rm -f "$wheel"; exit 1; }
    unzip -q -p "$wheel" mlx/lib/mlx.metallib > "$out"
    rm -f "$wheel"
    echo "mlx.metallib（macOS $os 用）: $(( $(stat -f %z "$out") / 1048576 ))MB"
}
# mlx-metal 0.32.5（uv.lock と同じもの）。macOS 14〜25 は 14 用、26 は 26 用、27 以降は 27 用を使う（engine の Metallib.swift）
fetch_metallib 14 https://files.pythonhosted.org/packages/82/9f/de0f97f5f59cef6335c5a22ce9f262da0f1743f70e7ab080286f5fb3bdee/mlx_metal-0.32.5-py3-none-macosx_14_0_arm64.whl c662c3543b9c5da2cbe121269cdf099d14447a48dac2d4d3e96965df3629c787
fetch_metallib 26 https://files.pythonhosted.org/packages/e7/a3/d8420d6f61fb704fd14be453eb1993baa01310155783c128739db3d7acd7/mlx_metal-0.32.5-py3-none-macosx_26_0_arm64.whl b63657c86bcdce634536717b2415464da7b944ef09134cb96e90b3dc8ad043eb
fetch_metallib 27 https://files.pythonhosted.org/packages/dc/a6/e139699af937908de4d570f2ab26c04be6aa16091da814c346186514c694/mlx_metal-0.32.5-py3-none-macosx_27_0_arm64.whl 4dc95a2960b5431ceb8f6a1bd7621449c09b71c43a4b864c92dbbf7ec8e01570
# SudachiDict full 20261015（uv.lock の sudachidict-full と同じ。sdist の setup.py が取る zip と同じもの）
dict_dir="$deps/sudachidict"
dict_sum=7c797531dea76f06b629fad39cb3a5bdb3a9e54c67ef3d9a869e61418426a7d1
if [[ -f "$dict_dir/system.dic" ]] && [[ "$(shasum -a 256 "$dict_dir/system.dic" | cut -d' ' -f1)" == "$dict_sum" ]]; then
    echo "SudachiDict: 取得済み"
else
    rm -rf "$dict_dir"; mkdir -p "$dict_dir"
    venv_dict="$root/.venv/lib/python3.12/site-packages/sudachidict_full/resources"
    if [[ -f "$venv_dict/system.dic" ]] && [[ "$(shasum -a 256 "$venv_dict/system.dic" | cut -d' ' -f1)" == "$dict_sum" ]]; then
        cp "$venv_dict/system.dic" "$venv_dict/LEGAL" "$venv_dict/LICENSE-2.0.txt" "$dict_dir/"
    else
        sdist="$dict_dir/sdist.tar.gz"
        curl -fsSL --proto '=https' -o "$sdist" https://files.pythonhosted.org/packages/e9/bc/b30da4050cccae8826e8ecc3ade7bc042419548be77148bd6ae788bfc069/sudachidict_full-20261015.tar.gz
        [[ "$(shasum -a 256 "$sdist" | cut -d' ' -f1)" == 95ca913091db8a6be42b3c13782a45fb6a5acd9446540d7199ec968c0bf8cdc7 ]] || { echo "SudachiDict の sdist の SHA-256 が違います" >&2; rm -rf "$dict_dir"; exit 1; }
        tar -xzf "$sdist" -C "$dict_dir" --strip-components 1 sudachidict_full-20261015/LEGAL sudachidict_full-20261015/LICENSE-2.0.txt
        zip="$dict_dir/dict.zip"
        curl -fsSL --proto '=https' -o "$zip" https://d2ej7fkh96fzlu.cloudfront.net/sudachidict/v1/sudachi-dictionary-20261015-full.zip
        unzip -q -p "$zip" sudachi-dictionary-20261015/system_full.dic > "$dict_dir/system.dic"
        rm -f "$sdist" "$zip"
    fi
    [[ "$(shasum -a 256 "$dict_dir/system.dic" | cut -d' ' -f1)" == "$dict_sum" ]] || { echo "SudachiDict の system.dic の SHA-256 が違います" >&2; rm -rf "$dict_dir"; exit 1; }
    echo "SudachiDict: full 20261015"
fi
# 声かどうかの判定 Silero VAD（MIT、snakers4/silero-vad v6.3）: ONNX を SHA-256 で確かめて取り、16kHz の重みだけを書き出す（.venv の onnx を使う）
silero_dir="$deps/silero"
silero_commit=63d4a2a7bfce8cd9bb39ed8fa0afcb5236d73e01
if [[ -f "$silero_dir/silero_vad_16k.bin" ]] && [[ "$(shasum -a 256 "$silero_dir/silero_vad_16k.bin" | cut -d' ' -f1)" == 1a432ac4e87b3fb18b0dc924daf40150f674e591f264bfadca2c70f015e37a02 ]]; then
    echo "Silero VAD: 取得済み"
else
    rm -rf "$silero_dir"; mkdir -p "$silero_dir"
    curl -fsSL --proto '=https' -o "$silero_dir/silero_vad.onnx" "https://raw.githubusercontent.com/snakers4/silero-vad/$silero_commit/src/silero_vad/data/silero_vad.onnx"
    [[ "$(shasum -a 256 "$silero_dir/silero_vad.onnx" | cut -d' ' -f1)" == f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31 ]] || { echo "Silero VAD の ONNX の SHA-256 が違います" >&2; rm -rf "$silero_dir"; exit 1; }
    curl -fsSL --proto '=https' -o "$silero_dir/LICENSE" "https://raw.githubusercontent.com/snakers4/silero-vad/$silero_commit/LICENSE"
    [[ "$(shasum -a 256 "$silero_dir/LICENSE" | cut -d' ' -f1)" == 2e63e9a38b6e8fc0c7bc37ce174caca1862870856c6daf5697cfb785e925520b ]] || { echo "Silero VAD の LICENSE の SHA-256 が違います" >&2; rm -rf "$silero_dir"; exit 1; }
    "$root/.venv/bin/python" -I "$root/tools/silero-vad-weights.py" "$silero_dir/silero_vad.onnx" "$silero_dir/silero_vad_16k.bin"
    [[ "$(shasum -a 256 "$silero_dir/silero_vad_16k.bin" | cut -d' ' -f1)" == 1a432ac4e87b3fb18b0dc924daf40150f674e591f264bfadca2c70f015e37a02 ]] || { echo "silero_vad_16k.bin の SHA-256 が違います" >&2; rm -rf "$silero_dir"; exit 1; }
    rm -f "$silero_dir/silero_vad.onnx"
    echo "Silero VAD: v6.3"
fi
# 「声さま」の字の書体 Klee One SemiBold（SIL OFL 1.1、Fontworks、fontworks-fonts/Klee）: アプリのアイコン、メニューバー、送った後の印、案内の印に使う
# macOS 付属の「クレー」は、配るアプリのアイコンやロゴへの使用がはっきりしないので、同じ書体の公開版を使う（0.16.0）
font_dir="$deps/fonts"
font_commit=8b0532731b63ad8a445ca341d8d7d941079b83ab
if [[ -f "$font_dir/KleeOne-SemiBold.ttf" ]] && [[ "$(shasum -a 256 "$font_dir/KleeOne-SemiBold.ttf" | cut -d' ' -f1)" == 9dbb25466c575f6dc8768a28845798f67fa5d47a5d20a6408c30c58d700a1044 ]]; then
    echo "Klee One: そのまま使います"
else
    rm -rf "$font_dir"; mkdir -p "$font_dir"
    curl -fsSL --proto '=https' -o "$font_dir/KleeOne-SemiBold.ttf" "https://raw.githubusercontent.com/fontworks-fonts/Klee/$font_commit/fonts/ttf/KleeOne-SemiBold.ttf"
    [[ "$(shasum -a 256 "$font_dir/KleeOne-SemiBold.ttf" | cut -d' ' -f1)" == 9dbb25466c575f6dc8768a28845798f67fa5d47a5d20a6408c30c58d700a1044 ]] || { echo "Klee One の SHA-256 が違います" >&2; rm -rf "$font_dir"; exit 1; }
    curl -fsSL --proto '=https' -o "$font_dir/OFL.txt" "https://raw.githubusercontent.com/fontworks-fonts/Klee/$font_commit/OFL.txt"
    [[ "$(shasum -a 256 "$font_dir/OFL.txt" | cut -d' ' -f1)" == e376b0df8e8a2345a9533db6f0a5333a1107975569ad9d1973a7ee557161ca38 ]] || { echo "Klee One の OFL.txt の SHA-256 が違います" >&2; rm -rf "$font_dir"; exit 1; }
    echo "Klee One: SemiBold"
fi
echo "できました: $deps"
