# _vendor

third-intelligence/Haas-ASR（Apache-2.0、コミット acc614f）から写したファイル。

- `vocabulary.py` … `src/haas_asr/vocabulary.py` をそのまま
- `segmenter.py` … `demos/segmenter.py`。変更は1行だけ（`from haas_asr.audio import SAMPLE_RATE` → 定数 16000）
- `LICENSE` … 元リポジトリのライセンス

Copyright は Third Intelligence, Inc.。`segmenter.py` の先頭には、Apache-2.0 の求めに従って、変えたことの注記を足した（2026-12-14）。それ以外、ここのファイルは直接編集せず、挙動を変えたいときは haas2me 側で包む。
