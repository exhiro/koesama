#!/bin/zsh
# エンジンを作る。Sudachi（Rust）を作ってから、Swift を作る。
#   ./engine/build.sh            release
#   ./engine/build.sh debug
set -euo pipefail
here="${0:A:h}"
config="${1:-release}"
[[ -d "$here/.deps/mlx-swift" ]] || { echo "先に ./tools/swift-deps.sh を実行してください" >&2; exit 1; }
# 版は pyproject.toml の1か所で決める。エンジンの版がずれていたら止める
version="$(sed -n 's/^version = "\(.*\)"/\1/p' "${here:h}/pyproject.toml" | head -1)"
grep -q "engineVersion = \"$version\"" "$here/Sources/KotodamaEngine/Version.swift" || { echo "engine/Sources/KotodamaEngine/Version.swift の版が pyproject.toml（$version）と違います" >&2; exit 1; }
cargo="${CARGO:-$HOME/.cargo/bin/cargo}"
# 作る Mac の場所（部品の置き場とプロジェクトのフォルダ）を、実行ファイルに残さない（Rust のエラーの文に入るファイルの場所など）
cargo_home="${CARGO_HOME:-$HOME/.cargo}"
(cd "$here/sudachi" && RUSTFLAGS="--remap-path-prefix=$cargo_home=/cargo --remap-path-prefix=${here:h}=." "$cargo" build --release --locked -q)
cd "$here"
# 作る Mac の場所を、実行ファイルに残さない（Swift と C/C++ の、ソースの場所）
swift build -c "$config" -Xswiftc -file-prefix-map -Xswiftc "${here:h}=." \
    -Xcc "-ffile-prefix-map=${here:h}=." -Xcxx "-ffile-prefix-map=${here:h}=."
