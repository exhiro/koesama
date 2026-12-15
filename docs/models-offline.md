# モデルを手で置く

[目次](README.md)

- ネットにつながらない Mac、またはメインの窓の「音声とモデル」から取得できない時の手順
- 別の機器でファイルを取り、USB メモリなどで写して配置

## 手順

1. 使うモデルの表のファイルを、**すべて**取る（ファイル名のリンクから取得可）
2. Finder の「移動」→「フォルダへ移動…」に `~/Library/Application Support/Kotodama/models/` と入れて開く
   - 無ければ、一度 Kotodama を起動すると作成
3. 表の「置き場所」のフォルダを作り、取ったファイルをそのまま入れる（名前は変えない）
4. 中身を確かめる（任意）: そのフォルダで `shasum -a 256 *` を実行し、表の SHA-256 と同じか見る
5. メインの窓（「Kotodama を開く…」）→「音声とモデル」を開き直すと、取得済みになり読み込み

- 版は下の表のとおりに固定。Hugging Face の最新版とは中身が違う場合あり。必ず表のリンク（版つき）から取る
- ファイルの大きさがすべて表と同じなら、アプリ側で「取得済み」と判定

<!-- この節の表は、app/Sources/haas2me-app/ModelLibrary.swift の ModelCatalog と同じ内容。版を変える時は両方を直す -->

## Haas-ja-v1.0（日本語の音声認識。必須）

- 取得元: https://huggingface.co/exhiro/Haas-ja-v1.0-mlx （版 `2ccbac1af332312f91c567c0db23173ca0608fdb`）。
  公式の重み（[third-intelligence/Haas-ja-v1.0](https://huggingface.co/third-intelligence/Haas-ja-v1.0)、Apache-2.0）を MLX 形式に変換したもの
- 置き場所: `~/Library/Application Support/Kotodama/models/Haas-ja-v1.0-mlx/`
- 合計: 1.23 GB

| ファイル | 大きさ | SHA-256 |
|---|---|---|
| [`config.json`](https://huggingface.co/exhiro/Haas-ja-v1.0-mlx/resolve/2ccbac1af332312f91c567c0db23173ca0608fdb/config.json) | 0.6 KB | `907721ac7efa8454a35ae492314e6de5fa8e9722d42b783963ae293d8f41f11b` |
| [`model.safetensors`](https://huggingface.co/exhiro/Haas-ja-v1.0-mlx/resolve/2ccbac1af332312f91c567c0db23173ca0608fdb/model.safetensors) | 1.23 GB | `b69412e9b545b7f9b061802d013c735c80d524c9bb5f7e0c6c65a485d1deae80` |
| [`tokenizer.model`](https://huggingface.co/exhiro/Haas-ja-v1.0-mlx/resolve/2ccbac1af332312f91c567c0db23173ca0608fdb/tokenizer.model) | 0.3 MB | `9bd7bcdff62e43200001cd4c258d22e475b7b3b1e0f64f8be8e6e046f402f38c` |
| [`LICENSE`](https://huggingface.co/exhiro/Haas-ja-v1.0-mlx/resolve/2ccbac1af332312f91c567c0db23173ca0608fdb/LICENSE) | 11.4 KB | `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30` |
| [`NOTICE`](https://huggingface.co/exhiro/Haas-ja-v1.0-mlx/resolve/2ccbac1af332312f91c567c0db23173ca0608fdb/NOTICE) | 1.0 KB | `47ee2dde5170b77f98522572808a705ecadd1afe40e9880ed7abb35452423fb1` |

<details><summary>ターミナルで取得する場合</summary>

```sh
dir="$HOME/Library/Application Support/Kotodama/models/Haas-ja-v1.0-mlx"
mkdir -p "$dir" && cd "$dir"
curl -fL -o config.json https://huggingface.co/exhiro/Haas-ja-v1.0-mlx/resolve/2ccbac1af332312f91c567c0db23173ca0608fdb/config.json
curl -fL -o model.safetensors https://huggingface.co/exhiro/Haas-ja-v1.0-mlx/resolve/2ccbac1af332312f91c567c0db23173ca0608fdb/model.safetensors
curl -fL -o tokenizer.model https://huggingface.co/exhiro/Haas-ja-v1.0-mlx/resolve/2ccbac1af332312f91c567c0db23173ca0608fdb/tokenizer.model
curl -fL -o LICENSE https://huggingface.co/exhiro/Haas-ja-v1.0-mlx/resolve/2ccbac1af332312f91c567c0db23173ca0608fdb/LICENSE
curl -fL -o NOTICE https://huggingface.co/exhiro/Haas-ja-v1.0-mlx/resolve/2ccbac1af332312f91c567c0db23173ca0608fdb/NOTICE
shasum -a 256 *
```

</details>

## Gemma 4 E2B（軽い。メモリ 8GB の Mac 向け）

- 取得元: https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit （版 `238767527555cb75a05732a84dff5d6ba0dd6809`）
- 置き場所: `~/Library/Application Support/Kotodama/models/llm/gemma-4-e2b-it-4bit/`
- 合計: 3.58 GB

| ファイル | 大きさ | SHA-256 |
|---|---|---|
| [`chat_template.jinja`](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/chat_template.jinja) | 17.3 KB | `2f1b4d75d067bae3fe44e676721c7f077d243bc007156cb9c2f8b5836613d082` |
| [`config.json`](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/config.json) | 6.4 KB | `6397cb6eca41b911d1dcab74e17941351057bd759284052a2331918ff6f9246c` |
| [`generation_config.json`](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/generation_config.json) | 0.2 KB | `d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de` |
| [`model.safetensors`](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/model.safetensors) | 3.55 GB | `038e39a37a7667373d2c3991375446b10c96ae1d717a68674870343db376b76e` |
| [`model.safetensors.index.json`](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/model.safetensors.index.json) | 0.2 MB | `edb157dbf495e23f37377af4a628a9ad13c4ee7937f93ccb36ec9e9a19940f16` |
| [`processor_config.json`](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/processor_config.json) | 1.3 KB | `de3e580aebdc98272d4c4547daffe6525fcbae18a83a0e0bcf0d7444d4ee6f37` |
| [`tokenizer.json`](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/tokenizer.json) | 32.2 MB | `cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f` |
| [`tokenizer_config.json`](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/tokenizer_config.json) | 2.7 KB | `080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656` |

<details><summary>ターミナルで取得する場合</summary>

```sh
dir="$HOME/Library/Application Support/Kotodama/models/llm/gemma-4-e2b-it-4bit"
mkdir -p "$dir" && cd "$dir"
curl -fL -o chat_template.jinja https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/chat_template.jinja
curl -fL -o config.json https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/config.json
curl -fL -o generation_config.json https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/generation_config.json
curl -fL -o model.safetensors https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/model.safetensors
curl -fL -o model.safetensors.index.json https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/model.safetensors.index.json
curl -fL -o processor_config.json https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/processor_config.json
curl -fL -o tokenizer.json https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/tokenizer.json
curl -fL -o tokenizer_config.json https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit/resolve/238767527555cb75a05732a84dff5d6ba0dd6809/tokenizer_config.json
shasum -a 256 *   # 上の表の SHA-256 と同じになること
```

</details>

## Gemma 4 E4B（標準。16GB 向け）

- 取得元: https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit （版 `475b9088d29754a3379866cf5aeb6b41acd313c2`）
- 置き場所: `~/Library/Application Support/Kotodama/models/llm/gemma-4-e4b-it-4bit/`
- 合計: 5.18 GB

| ファイル | 大きさ | SHA-256 |
|---|---|---|
| [`chat_template.jinja`](https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/chat_template.jinja) | 17.3 KB | `2f1b4d75d067bae3fe44e676721c7f077d243bc007156cb9c2f8b5836613d082` |
| [`config.json`](https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/config.json) | 6.6 KB | `780ccb3a514a5f1ced161d383f948fc22eca9b84b752ca19494f625bd9bad7a6` |
| [`generation_config.json`](https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/generation_config.json) | 0.2 KB | `d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de` |
| [`model.safetensors`](https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/model.safetensors) | 5.15 GB | `932b8271fc3fe65adcc78b96c10c6268bbfb13e8f67d1358727c0d6ee97e1eff` |
| [`model.safetensors.index.json`](https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/model.safetensors.index.json) | 0.2 MB | `f8accac59ee7efe87e0c298c854610b262c3cadd477407503147c71209ff0093` |
| [`processor_config.json`](https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/processor_config.json) | 1.3 KB | `de3e580aebdc98272d4c4547daffe6525fcbae18a83a0e0bcf0d7444d4ee6f37` |
| [`tokenizer.json`](https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/tokenizer.json) | 32.2 MB | `cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f` |
| [`tokenizer_config.json`](https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/tokenizer_config.json) | 2.7 KB | `080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656` |

<details><summary>ターミナルで取得する場合</summary>

```sh
dir="$HOME/Library/Application Support/Kotodama/models/llm/gemma-4-e4b-it-4bit"
mkdir -p "$dir" && cd "$dir"
curl -fL -o chat_template.jinja https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/chat_template.jinja
curl -fL -o config.json https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/config.json
curl -fL -o generation_config.json https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/generation_config.json
curl -fL -o model.safetensors https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/model.safetensors
curl -fL -o model.safetensors.index.json https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/model.safetensors.index.json
curl -fL -o processor_config.json https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/processor_config.json
curl -fL -o tokenizer.json https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/tokenizer.json
curl -fL -o tokenizer_config.json https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit/resolve/475b9088d29754a3379866cf5aeb6b41acd313c2/tokenizer_config.json
shasum -a 256 *   # 上の表の SHA-256 と同じになること
```

</details>

## Gemma 4 12B（高品質。24GB 以上向け）

- 取得元: https://huggingface.co/mlx-community/gemma-4-12B-it-4bit （版 `73bcf09092aa277861d5a191b989b666f7f32e8f`）
- 置き場所: `~/Library/Application Support/Kotodama/models/llm/gemma-4-12B-it-4bit/`
- 合計: 6.77 GB

| ファイル | 大きさ | SHA-256 |
|---|---|---|
| [`chat_template.jinja`](https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/chat_template.jinja) | 17.5 KB | `36e3a42e5cf14cd0020e72d92e1fdd9970f59b82170e421f0cbe1bb42bead3f0` |
| [`config.json`](https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/config.json) | 5.4 KB | `fbc1c1cb48ed86ec98482b2d41f5a03d3991aba74b7c29a93d430761e6518a38` |
| [`generation_config.json`](https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/generation_config.json) | 0.3 KB | `a8349d9bd64cc5841297fcb5002f0fdc4749c473c8f1b10ea337f9ce4ee7014e` |
| [`model-00001-of-00002.safetensors`](https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/model-00001-of-00002.safetensors) | 5.35 GB | `0d58feed0c98a69c07317b4481aeae5ab2785f12a496ea96ab24c4842808de78` |
| [`model-00002-of-00002.safetensors`](https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/model-00002-of-00002.safetensors) | 1.39 GB | `5b00a1bcb596ce6e827b4cdea6ecf2a0f35bb01306eb87c1ea4b3bcde36c7755` |
| [`model.safetensors.index.json`](https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/model.safetensors.index.json) | 0.1 MB | `9ac99e7a6cf3e4d40eb8df01644fe9c04036ace94f3389df35db9d9449758516` |
| [`processor_config.json`](https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/processor_config.json) | 0.9 KB | `016a1db9c4f41ea0c61919c46855ea5e7c45c6e4ae4bfbedfb5b6bed79a2fe92` |
| [`tokenizer.json`](https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/tokenizer.json) | 32.2 MB | `cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f` |
| [`tokenizer_config.json`](https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/tokenizer_config.json) | 2.7 KB | `fc1384a911d2c9860ac07bc3ceafff20bff26695991744b7dbe5e1e4522bfa57` |

<details><summary>ターミナルで取得する場合</summary>

```sh
dir="$HOME/Library/Application Support/Kotodama/models/llm/gemma-4-12B-it-4bit"
mkdir -p "$dir" && cd "$dir"
curl -fL -o chat_template.jinja https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/chat_template.jinja
curl -fL -o config.json https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/config.json
curl -fL -o generation_config.json https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/generation_config.json
curl -fL -o model-00001-of-00002.safetensors https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/model-00001-of-00002.safetensors
curl -fL -o model-00002-of-00002.safetensors https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/model-00002-of-00002.safetensors
curl -fL -o model.safetensors.index.json https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/model.safetensors.index.json
curl -fL -o processor_config.json https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/processor_config.json
curl -fL -o tokenizer.json https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/tokenizer.json
curl -fL -o tokenizer_config.json https://huggingface.co/mlx-community/gemma-4-12B-it-4bit/resolve/73bcf09092aa277861d5a191b989b666f7f32e8f/tokenizer_config.json
shasum -a 256 *   # 上の表の SHA-256 と同じになること
```

</details>

## Parakeet TDT 0.6B v2（英語の音声認識）

- 取得元: https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2 （版 `8ae155301e23d820d82aa60d24817c900e69e487`）
- 置き場所: `~/Library/Application Support/Kotodama/models/parakeet-tdt-0.6b-v2-mlx/`
- 合計: 2.47 GB

| ファイル | 大きさ | SHA-256 |
|---|---|---|
| [`config.json`](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2/resolve/8ae155301e23d820d82aa60d24817c900e69e487/config.json) | 36.2 KB | `9bd323e60afe2615c983a5d9fc3a2c0470df2a03edf90c0f861bd59509d07264` |
| [`model.safetensors`](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2/resolve/8ae155301e23d820d82aa60d24817c900e69e487/model.safetensors) | 2.47 GB | `b958c37a6baa6874a279108755c8f2818e27bf647d72d54800a234a421341dfe` |
| [`tokenizer.model`](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2/resolve/8ae155301e23d820d82aa60d24817c900e69e487/tokenizer.model) | 0.3 MB | `5a3a82c48998709f9bc9f5db2924d99a899d20bf82550ca52272da7c7557b0a0` |
| [`tokenizer.vocab`](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2/resolve/8ae155301e23d820d82aa60d24817c900e69e487/tokenizer.vocab) | 10.4 KB | `dbe7ec6bd066c4526080940e1614e6582b9161515e856c2c39a1d49267c88cbc` |
| [`vocab.txt`](https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2/resolve/8ae155301e23d820d82aa60d24817c900e69e487/vocab.txt) | 5.1 KB | `70b25deed256d79365a3c290d6191c31cc2315d952faf18d5c3a334f46e4866e` |

<details><summary>ターミナルで取得する場合</summary>

```sh
dir="$HOME/Library/Application Support/Kotodama/models/parakeet-tdt-0.6b-v2-mlx"
mkdir -p "$dir" && cd "$dir"
curl -fL -o config.json https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2/resolve/8ae155301e23d820d82aa60d24817c900e69e487/config.json
curl -fL -o model.safetensors https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2/resolve/8ae155301e23d820d82aa60d24817c900e69e487/model.safetensors
curl -fL -o tokenizer.model https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2/resolve/8ae155301e23d820d82aa60d24817c900e69e487/tokenizer.model
curl -fL -o tokenizer.vocab https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2/resolve/8ae155301e23d820d82aa60d24817c900e69e487/tokenizer.vocab
curl -fL -o vocab.txt https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v2/resolve/8ae155301e23d820d82aa60d24817c900e69e487/vocab.txt
shasum -a 256 *   # 上の表の SHA-256 と同じになること
```

</details>
