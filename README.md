# KoeSama

Mac の中だけで動く、日本語の音声入力アプリ（旧名 Kotodama）

- サイト: [koesama.com](https://koesama.com/)
- ダウンロード: [Releases](https://github.com/exhiro/koesama/releases)（署名・公証済み）
- 説明書: [docs](docs/README.md)

## 動作環境

- Apple Silicon の Mac
- macOS 14 以降
- メモリ 8GB 以上
- 会議・面談の録音は macOS 14.2 以降

## 機能

- キーを押して話す → カーソルの位置に入力
- 日本語（Haas-ja）と英語（Parakeet）の認識
- Gemma 4 での句読点・誤変換の整え
- 声での指示（英語に、丁寧に、要約 など）
- 単語帳
- 画面の文脈を使った聞き違いの修正
- 編集モード（選択中の文の書き換え）
- 声の判定による誤入力の抑制
- ファイルの文字起こし（ベータ）
- チャット（ベータ）: 画像・書類の読み取り、過去の会話の参照
- エージェント（ベータ）: フォルダの整理、名前の付け直し、表・まとめ、黒塗り。元に戻せる
- 会議・面談の録音（ベータ）: 自分と相手を分けた文字起こし、アプリ内の再生
- 履歴とダッシュボード
- 外部の LLM の利用（ベータ・任意）

## プライバシー

- 音声・文章の外部への送信なし
- 利用状況・クラッシュの報告なし
- 履歴・会話・録音は暗号化して保存（鍵はキーチェーン）
- 通信はモデルの取得時（huggingface.co）、外部の LLM の設定時、チャットの iCloud 同期をオンにした時（暗号化のまま）のみ
- データは `~/Library/Application Support/KoeSama/`

## モデル

| モデル | 用途 | 大きさ |
|---|---|---|
| [Haas-ja-v1.0](https://huggingface.co/exhiro/Haas-ja-v1.0-mlx) | 日本語の認識（必須） | 1.2GB |
| Gemma 4 E2B / E4B / 12B | 整え・チャット・エージェント（任意） | 3.6〜6.8GB |
| Parakeet TDT 0.6B v2 | 英語の認識（任意） | 2.5GB |

- アプリの中から取得
- [オフラインでの配置](docs/models-offline.md)

## ビルド

必要: Xcode Command Line Tools、Rust、[uv](https://docs.astral.sh/uv/)

```sh
mkdir -p third_party && cd third_party
git clone https://github.com/basyauma-tech/haas-ja-local.git && git -C haas-ja-local checkout c56919f
git clone https://github.com/third-intelligence/Haas-ASR.git && git -C Haas-ASR checkout acc614f
cd ..
uv sync
./tools/swift-deps.sh
./app/make-dist.sh   # → dist/KoeSama.app
```

- テスト: `uv run pytest`
- 詳細: [docs/dev/build.md](docs/dev/build.md)

## ライセンス

- コード: [Apache License 2.0](LICENSE)
- モデル・ライブラリ: [THIRD_PARTY.md](THIRD_PARTY.md)
- 「KoeSama」の名前とアイコンは対象外
