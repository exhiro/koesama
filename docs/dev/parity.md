# 比べ合わせ（parity）

[目次](../README.md)

Swift のエンジンが、Python 版（`src/haas2me/`）と同じ結果を出すかの確認の仕組み。

- 正解は Python 版で作成（`engine/parity/*.py`）
- Swift 版の `kotodama-engine parity-*` で、その正解と比較
- 一致すれば終了コード 0、違いがあれば 1
- 材料は手元の録音の記録（`data/`）。**正解のファイルには記録の文章が入るため、リポジトリの外に置く**
- Python は `.venv/bin/python -I` で実行

## 組み合わせ

| 正解を作る | 比べる | 中身 |
|---|---|---|
| `text_cases.py` | `parity-text <答え.json> <system.dic>` | 読み、語の区切り、数字の直し、単語帳の置き換え、後押しのつづり、句読点の取り入れ、`guarded`、声の指示、画面の語、利用者の直し |
| `asr_cases.py` | `parity-asr <置き場> <モデル> <metallib>` | トークン、後押しの列、長い音声の分け方、認識結果（text / plain / boosted）、速さ |
| `polish_cases.py` | `parity-polish <置き場> <LLM> <system.dic> <metallib>` | 整え（punct / clean、文脈とヒント語の有無）、指示、英字の語の読み |
| `english_cases.py` | `parity-english <置き場> <モデル> <metallib>` | フィルタバンク、窓、英語の認識 |
| `serve_cases.py` | `serve --replay` → `serve_compare.py` | アプリとのやりとり全体（返事、保存した記録、FLAC） |

- `serve_cases.py` は、記録の録音から、アプリが送るメッセージの列を作成。中身は saving、keys、壊れた JSON、知らない type、試し聞き、cancel、数字キー、target、screen、reload、llm、screen_forget、英語
- `serve_compare.py` は、かかった時間、時刻、記録の名前、版は比較の対象外

## 調べる時だけ使うもの

| コマンド | 中身 |
|---|---|
| `parity-mel` / `parity-fft` / `parity-sincos` | 日本語の log-mel、FFT、sin/cos を段ごとに比較 |
| `parity-english-stages` / `parity-english-mel` | 英語の mel とエンコーダの値を比較 |
| `parity-gemma-logits` | Gemma の点（logits）を比較 |
| `profile-asr` / `profile-step` | 認識の各段と、デコード1歩の時間を計測 |

- これらの引数は位置で決まり、数の確認なし。足りないと異常終了

## 結果を同じにするための決まり

- MLX は、Python の配布版と同じ作り（作り置きの `mlx.metallib`、`-O3`、`NDEBUG`）に統一（`tools/swift-deps.sh`）
- `MLX_ENABLE_TF32=0`（float32 の行列積を TF32 に落とさないため）
- numpy と同じ順に足す計算（`npRMS`、`npSum32`、`npSinCos` など）を自前で実装
