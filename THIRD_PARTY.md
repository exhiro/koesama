# 使っているモデルとソフトウェアのライセンス

KoeSama 自体のコードは Apache License 2.0（`LICENSE`）です。
下のモデルとライブラリは、このリポジトリには入っておらず、セットアップの時にそれぞれの配布元から取得します。
ビルドしたアプリにこれらを同梱して配る場合は、この一覧の「配る時に必要なこと」を守ってください。

確認日: 2026-12-14

## モデル

| 名前 | 使い道 | 配布元 | ライセンス | 配る時に必要なこと |
|---|---|---|---|---|
| Haas-ja-v1.0 | 日本語の音声認識 | [third-intelligence/Haas-ja-v1.0](https://huggingface.co/third-intelligence/Haas-ja-v1.0)（MLX 版: [exhiro/Haas-ja-v1.0-mlx](https://huggingface.co/exhiro/Haas-ja-v1.0-mlx)） | Apache-2.0 | ライセンス文を添える。MLX 形式に変換したこと（変更）を明記する |
| Parakeet TDT 0.6B v2 | 英語の音声認識 | [nvidia/parakeet-tdt-0.6b-v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2)（MLX 版: mlx-community/parakeet-tdt-0.6b-v2） | CC-BY-4.0 | 作者（NVIDIA）の表示、ライセンスへのリンク、変更（MLX 形式への変換）の明記 |
| Gemma 4（E2B / E4B / 12B） | 整えと翻訳 | [google/gemma-4-E4B-it](https://huggingface.co/google/gemma-4-E4B-it) ほか（4bit 版: mlx-community） | Apache-2.0 | ライセンス文を添える。4bit に量子化したこと（変更）を明記する |

- Gemma 4 は、2026-04-02 に Google が Apache-2.0 で公開した（[Google Open Source Blog](https://opensource.googleblog.com/2026/03/gemma-4-expanding-the-gemmaverse-with-apache-20.html)）。
  mlx-community の変換版の説明（README の `license: gemma`）は古い書き方のままだが、元のモデルのライセンスは Apache-2.0
- 4bit 版と Parakeet の MLX 版は第三者（mlx-community）の変換。アプリは版を固定して取り、SHA-256 で中身を確かめる。
  いずれ公式の重みから自分で変換し直す予定
- 日本語のモデルは、アプリに入れない（0.7.0 から）。公式の .nemo（版 660728d）を haas-ja-local（コミット c56919f）で手元で変換し、
  [exhiro/Haas-ja-v1.0-mlx](https://huggingface.co/exhiro/Haas-ja-v1.0-mlx) に公開した。アプリは版 `2ccbac1` に固定して取り、SHA-256 で中身を確かめる。
  公開したリポジトリには `LICENSE`（Apache-2.0 の全文）と、元の著作権表示・変換したこと・開発元と無関係であることを書いた `NOTICE` を入れ、アプリはこの2つも一緒に取る。
  重みは basyauma-tech/Haas-ja-v1.0-mlx（版 e59c1cc）と同じ（テンソルの中身が一致することを 2026-12-14 に確かめた）

## アプリが動く時に使う部品（0.5.0 から。エンジンは Swift の `koesama-engine`）

配る形のアプリには、下の部品を組み込んだエンジンと、ライセンス文（`Contents/Resources/licenses/third_party/`、`tools/third-party-licenses.sh` が集める）を入れる。

| 名前 | ライセンス | 備考 |
|---|---|---|
| mlx-swift 0.33.1（中の MLX 0.32.5、mlx-c、fmt、nlohmann/json、metal-cpp） | MIT / Apache-2.0 | ml-explore。`tools/swift-deps.sh` がビルドの設定だけ書き換える |
| mlx-metal 0.32.5 の `mlx.metallib` | MIT | MLX の作り置きの Metal の部品。macOS 14 用・26 用・27 用の3つを入れる |
| mlx-swift-lm 3.33.0 | MIT | Gemma の読み込みと計算 |
| swift-transformers / swift-jinja / swift-huggingface | Apache-2.0 / MIT | 文字の区切り（トークナイザー）とチャットのひな形 |
| swift-collections / swift-numerics / swift-crypto / swift-asn1 / swift-syntax | Apache-2.0（Swift の例外つき） | Apple / swiftlang。swift-crypto と swift-asn1 は `NOTICE.txt` を同梱する |
| EventSource / yyjson | MIT | 上の部品が使う |
| sudachi.rs（rev 5de0410）と Rust の部品（regex、serde ほか約40） | Apache-2.0 / MIT ほか | 読み（形態素解析）。一覧と版は `engine/sudachi/Cargo.lock` |
| Silero VAD v6.3（重み。[snakers4/silero-vad](https://github.com/snakers4/silero-vad)、コミット 63d4a2a） | MIT | 声かどうかの判定（0.12.9 から）。ONNX から 16kHz の重みだけを取り出し（`tools/silero-vad-weights.py`）、計算は Swift に写した（`VoiceDetector.swift`）。ライセンス文を同梱する |
| Klee One SemiBold（書体。[fontworks-fonts/Klee](https://github.com/fontworks-fonts/Klee)、コミット 8b05327） | SIL OFL 1.1 | アプリのアイコン・メニューバー・送った後の印・案内の「声」「声さま」の字（0.16.0 から）。アプリに同梱し、起動の時にアプリの中だけに登録する。ライセンス文（`OFL.txt`）を同梱する。書体は単体で売らない、名前を変えて配る時は予約名「Klee」を使わない |
| SudachiDict full 20261015 | Apache-2.0 | 一部が UniDic 由来。`LEGAL` にある UniDic（BSD-3-Clause）の著作権表示を同梱する |
| pocketfft（コミット 33ae5dc） | BSD-3-Clause | `engine/Sources/CPocketFFT/` にそのまま入れた。numpy が使うものと同じ |
| libswiftCompatibilitySpan.dylib | Apache-2.0（Swift の例外つき） | Swift の実行時の部品。macOS 26 より前の Mac で要る |

計算の手順を Python の部品から写したもの（Python 版と結果を最後の桁まで合わせるため。ライセンス文は `engine/licenses/`）:
- numpy（BSD-3-Clause）: float32 の sin/cos、float64 の足し合わせ（pairwise）、percentile
- parakeet-mlx（Apache-2.0）: 英語の認識（Parakeet TDT）の前処理・エンコーダー・読み出し
- mlx-lm（MIT）: 文章を作る手順（先読みの区切り方、確率の計算）
- haas-ja-local（Apache-2.0、`NOTICE` を同梱）と Haas-ASR（Apache-2.0）: 日本語の認識と区切り

LGPL の部品（0.4 まで入れていた soxr と libsndfile）は、0.5.0 から入っていない。音声のファイルは macOS の部品（AudioToolbox）で読み書きする。

## 開発と比べ合わせの時だけ使うもの（Python。配るアプリには入れない）

`src/haas2me/` の Python 版のエンジンは、Swift 版と結果を比べる元（`engine/parity/`）として残している。

| 名前 | ライセンス | 備考 |
|---|---|---|
| haas-ja-local | Apache-2.0 | `NOTICE`（Basyauma Technologies LLC） |
| MLX / mlx-metal / mlx-lm | MIT | |
| parakeet-mlx | Apache-2.0 | |
| SudachiPy / SudachiDict (full) | Apache-2.0 | |
| sentencepiece / tokenizers / transformers / huggingface_hub / safetensors | Apache-2.0 | |
| numpy | BSD-3-Clause ほか | |
| sounddevice | MIT | |
| soundfile | BSD-3-Clause | 中の libsndfile は LGPL-2.1 |
| soxr | LGPL-2.1-or-later | |
| tqdm / regex / pydantic、click、typer、rich、Jinja2 など | MPL-2.0・MIT / Apache-2.0 / MIT・BSD・ISC・PSF | |

変換の時だけ使うもの（`pyproject.toml` の `convert` の組）: torch（BSD-3-Clause）、onnx / onnxruntime（Apache-2.0 / MIT）。

## このリポジトリに入っている第三者のコード

- `engine/Sources/CPocketFFT/` … pocketfft（上の表）
- `src/haas2me/_vendor/` … [third-intelligence/Haas-ASR](https://github.com/third-intelligence/Haas-ASR)（コミット acc614f、Apache-2.0、Copyright Third Intelligence, Inc.）。
  `segmenter.py` は1行だけ変えた（ファイルの先頭に記載）
