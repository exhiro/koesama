# KoeSama

Mac の中だけで動作する、日本語の音声入力アプリ。旧名 Kotodama（0.16.0 で改名。[移り方](docs/install.md#kotodama-から移る0160)）。

- キーを押して話す → 離すとカーソルの位置に文字を入力
- 音声も文字も、Mac の外への送信なし
- Apple Silicon の Mac、macOS 14 以降、メモリ 8GB 以上

使い方: [説明書](docs/README.md)　サイト: [koesama.com](https://koesama.com/)

## ダウンロード

[Releases](https://github.com/exhiro/koesama/releases) から `KoeSama.zip` を取得。

> **Apple の公証なし。** 初めて開く時に「開発元を確認できない」と出て停止。
> 開き方は説明書の[入れ方](docs/install.md#公証していないアプリの開き方)。気になる場合は、下の手順で自分でビルド可。

- 開発中のソフトウェア

## 主な機能

- **音声入力**: 日本語（[Haas-ja-v1.0](https://huggingface.co/third-intelligence/Haas-ja-v1.0)）と英語（Parakeet）。録音中に E で切り替え
- **整え**: Gemma 4 で句読点を付加。「英語にして」「丁寧にして」などの指示も
- **単語帳**: 名前や専門用語の登録で、聞き取りを改善
- **画面の文脈**: 入力先の画面の言葉を手がかりに、聞き違いを修正
- **編集モード**: 選択中の文章や直前の文を、声と数字キーの指示で書き換え
- **送った後の印**: 入れた文のそばに小さな印。押すと整え直し・指示で書き換え・元に戻す
- **話していない時の誤入力の抑制**: 声の判定（Silero VAD）で、雑音からの文字を破棄
- **ファイルの文字起こし（ベータ）**: 音声・動画ファイルをこの Mac の中で文字に。txt / md で書き出し
- **履歴と統計**: メインの窓のダッシュボードで、入力した文章の履歴と文字数を確認（[履歴と統計](docs/history.md)）

## データの扱い

- 音声・認識結果・画面の文字の送信なし。利用状況やクラッシュの報告の送信もなし
- 通信は、モデルの取得ボタンを押した時（huggingface.co）と、外部の LLM（ベータ）を設定した時のみ
- 外部の LLM を設定した時は、指示の文章（音声ではない）をそのサーバーへ送信（この Mac の外は https のみ）
- 整えに外部の LLM を選んだ時（非推奨）は、話した文章をすべてそのサーバーへ送信
- メモリを減らしたい時: [メモリの使用量と、減らす方法](docs/memory.md)
- 録音の保存は既定でオフ
- 入力の履歴は既定でオン。この Mac の中のみに保存。オフ可
- データはすべて `~/Library/Application Support/KoeSama/`
- 取り除く時: メインの窓（「KoeSama を開く…」）→「音声とモデル」→「KoeSama を Mac から取り除く…」

## モデル

アプリにモデルは同梱なし。初めての起動の案内か、メインの窓（「KoeSama を開く…」）→「音声とモデル」で取得。

| モデル | 用途 | 大きさ | 取得元 |
|---|---|---|---|
| Haas-ja-v1.0 | 日本語の認識（必須） | 1.2GB | [exhiro/Haas-ja-v1.0-mlx](https://huggingface.co/exhiro/Haas-ja-v1.0-mlx) |
| Gemma 4 E2B / E4B / 12B | 整え（どれか1つ） | 3.6〜6.8GB | mlx-community |
| Parakeet TDT 0.6B v2 | 英語の認識 | 2.5GB | mlx-community |

- 版を固定し、中身は SHA-256 で確認
- ネットにつながらない Mac 向けに、[手で置く方法](docs/models-offline.md)あり

## ビルド方法

必要なもの: Xcode Command Line Tools、Rust（`cargo`）、[uv](https://docs.astral.sh/uv/)、Hugging Face の CLI（`hf`）

```sh
# 1. 第三者のコード（コミットを固定）
mkdir -p third_party && cd third_party
git clone https://github.com/basyauma-tech/haas-ja-local.git && git -C haas-ja-local checkout c56919f
git clone https://github.com/third-intelligence/Haas-ASR.git && git -C Haas-ASR checkout acc614f
cd ..

# 2. Python の環境と、エンジンの部品（Silero VAD の重みの取り出しに Python を使うため、この順）
uv sync
./tools/swift-deps.sh

# 3. アプリを作る → dist/KoeSama.app
./app/make-dist.sh
```

- モデルはアプリの中から取得
- 開発の形（`./app/make-app.sh`）で動かす時のみ、モデルを `models/` に配置:

```sh
hf download exhiro/Haas-ja-v1.0-mlx --revision 2ccbac1af332312f91c567c0db23173ca0608fdb \
  config.json model.safetensors tokenizer.model LICENSE NOTICE --local-dir models/Haas-ja-v1.0-mlx
hf download mlx-community/gemma-4-e4b-it-4bit --local-dir models/llm/gemma-4-e4b-it-4bit   # 整え（任意）
```

- テスト: `uv run pytest`
- 配る形と開発の形の同時起動は禁止（録音と入力が二重になるため）
- 作り直すたびの許可の取り直しを避ける、自分用の証明書: `./app/make-cert.sh`
- 配る時の署名: `KOESAMA_SIGN_ID="Developer ID Application: …" ./app/make-dist.sh`、そのあと Apple の公証

## ライセンス

- コード: [Apache License 2.0](LICENSE)
- モデルとライブラリ: [THIRD_PARTY.md](THIRD_PARTY.md)
- 「KoeSama」の名前とアイコンは、ライセンスの対象外。改変して配る時は、別の名前とアイコンを使用
