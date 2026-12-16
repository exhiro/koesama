# ビルドと配布

[目次](../README.md)

## 必要なもの

- Apple Silicon の Mac、macOS 14 以降
- Xcode Command Line Tools（Xcode は不要）
- Rust（`cargo`）
- [uv](https://docs.astral.sh/uv/)（Python の環境。比べ合わせとテストに使用）
- Hugging Face の CLI（`hf`。開発の形でモデルを置く時のみ）

## 手順

```sh
# 1. 第三者のコード（コミットを固定）
mkdir -p third_party && cd third_party
git clone https://github.com/basyauma-tech/haas-ja-local.git && git -C haas-ja-local checkout c56919f
git clone https://github.com/third-intelligence/Haas-ASR.git && git -C Haas-ASR checkout acc614f
cd ..

# 2. Python の環境と、エンジンの部品（Silero VAD の重みの取り出しに .venv の onnx を使うため、この順）
uv sync
./tools/swift-deps.sh

# 3. 配る形のアプリ → dist/KoeSama.app
./app/make-dist.sh
```

## 各スクリプト

### `tools/swift-deps.sh`

エンジンの部品を、版を固定して `engine/.deps/` に取得。実行は初めの1回と、版を変えた時。

- mlx-swift 0.33.1、mlx-swift-lm 3.33.0（タグとコミットを確認）
- mlx-swift の Package.swift の書き換え
  - `.metal` はビルドしない（理由: Xcode なしでも作れるようにするため）。代わりに、同じ版の Python の MLX（mlx-metal 0.32.5）の作り置きの `mlx.metallib` を使用
  - C++ は `-O3` と `NDEBUG` でビルド
  - 理由: どれも、Python 版と計算の結果を最後の桁まで同じにするため
- `mlx.metallib`（macOS 14 / 26 / 27 用）と SudachiDict full 20261015 を、SHA-256 を確かめて取得
- Silero VAD v6.3（MIT）: ONNX と LICENSE をコミット固定・SHA-256 確認で取得し、`tools/silero-vad-weights.py` で16kHz の重みだけを `silero/silero_vad_16k.bin`（約1.2MB）に書き出し（0.12.9）
- 通信はこのスクリプトの実行中のみ。できたアプリは通信なし（モデルの取得ボタンを除く）

### `engine/build.sh [release|debug]`

- `pyproject.toml` の版と `engine/Sources/KoeSamaEngine/Version.swift` の `engineVersion` が違えば停止
- Sudachi（`engine/sudachi/`、Rust）を静的ライブラリにしてから、Swift をビルド
- 作った Mac のフォルダの場所は、実行ファイルに残さない（`-file-prefix-map`、`--remap-path-prefix`）

### `app/make-dist.sh`（配る形）

1. アプリのビルド
2. エンジンをビルドし、`.app/Contents/Resources/engine/` に格納（`mlx.metallib` 3つ、SudachiDict、`silero/`（重みと LICENSE）、Swift の互換の部品）
3. 設定のひな形（`public/` の vocab / commands / models）と、ライセンス文の格納
4. ホームフォルダの場所がどこにも残っていないかの確認
5. 中から順に署名

- モデルは同梱なし（0.7.0 から）
- 起動はしない

| 環境変数 | 意味 | 最初の値 |
|---|---|---|
| `KOESAMA_SIGN_ID` | 署名に使う証明書 | 自作の「haas2me local signing」があればそれ、無ければその場かぎりの署名 |
| `KOESAMA_BUNDLE_ID` | 識別子 | `com.exhiro.koesama` |

- `Developer ID Application: …` を指定すると、hardened runtime と時刻の印を付加。公証は別途

### `app/make-app.sh`（開発の形）

- プロジェクトの直下に `KoeSama.app` を作成。エンジン、部品、モデルは、プロジェクトのフォルダのものを使用。ほかの Mac では動作不可
- 識別子は `haas2me-app`。データの置き場はプロジェクトのフォルダ
- モデルの置き場は `models/`:

```sh
hf download exhiro/Haas-ja-v1.0-mlx --revision 2ccbac1af332312f91c567c0db23173ca0608fdb \
  config.json model.safetensors tokenizer.model LICENSE NOTICE --local-dir models/Haas-ja-v1.0-mlx
hf download mlx-community/gemma-4-e4b-it-4bit --local-dir models/llm/gemma-4-e4b-it-4bit   # 整え（任意）
```

### `app/make-cert.sh`

- 自分の Mac だけで使う、署名用の証明書「haas2me local signing」を作成（1回だけ）
- これで署名すると、作り直しても Mac からは同じアプリ扱い。マイクとアクセシビリティの許可の入れ直しが不要
- 消す時は「キーチェーンアクセス」で、証明書と秘密鍵を削除

## 版

- 版は `pyproject.toml` の1か所で管理。`Version.swift` の `engineVersion` と `uv.lock` もそろえる
- アプリの版（`CFBundleShortVersionString`）は、ビルドの時に `pyproject.toml` から設定

## テスト

- `uv run pytest`: Python 版のテスト（モデルが要るものは、無ければスキップ）
- Swift 版は [比べ合わせ](parity.md) で、Python 版と結果が同じかを確認
- アプリは「確かめ用の指定」で部品ごとに確認（[しくみ](architecture.md#アプリの確かめ用の指定)）

## 配る

1. `KOESAMA_SIGN_ID="Developer ID Application: 名前 (TEAMID)" ./app/make-dist.sh`（hardened runtime と時刻の印つき）
2. `ditto -c -k --keepParent dist/KoeSama.app submit.zip`（署名を壊さずに圧縮）
3. `xcrun notarytool submit submit.zip --keychain-profile <名前> --wait`（公証。資格は先に `notarytool store-credentials` でキーチェーンへ）
4. `xcrun stapler staple dist/KoeSama.app`（公証の結果を綴じる）
5. `ditto -c -k --keepParent dist/KoeSama.app KoeSama.zip` を作り直し、`shasum -a 256 KoeSama.zip` をリリースの説明に記載
6. GitHub の Releases に `KoeSama.zip` をアップロード

- 0.17.0（2026/12/16）から Developer ID で署名し、公証して配布。0.16.0 までは自作の証明書で、公証なし
- 毎回同じ Developer ID で署名すれば、利用者の Mac で許可を引き継ぎ
