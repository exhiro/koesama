# エンジンの中身

[目次](../README.md)

- `engine/Sources/KoeSamaEngine/` の多くは、Python 版（`src/haas2me/`）を Swift に写したもの
- 目標は「同じ入力なら、最後の桁まで同じ出力」。確かめ方: [比べ合わせ](parity.md)

## 区切り（`Live.swift`、`Server.swift`）

- 音を30ms（480サンプル）のフレームに整列
- 無音の線: 直近約12秒の音の大きさのうち、静かな側の10%を雑音とみなし、その2.5倍（0.004〜0.012 の範囲）
- 区切りの決まり
  - 無音が0.7秒続いたら、区切りの終わり
  - 14秒を超えたら、最後の3秒の中のいちばん静かな所で切断
  - 声が出る前の0.3秒は、区切りの頭に付加（理由: 語頭を切らないため）
  - 読む条件: 録音1回あたり、音が0.5秒・声が0.15秒。録音の終わりは、声が0.09秒
- 区切りの途中は、0.25秒ごとに区切り全体を読み直して `pending` を送信。ただし、前回の読み直しから声が増えた時だけ（0.14.1。黙っている間に表示が揺れないため）
- 区切りが終わったら、もう一度読んで確定。確定した区切りは、間ができた時に1回だけ整える（0.14.2）。話し終わった後、区切りが2つ以上なら全文を整え直し

## 声の判定（`VoiceDetector.swift`、0.12.9）

- Silero VAD v6.3（MIT）の16kHz の形を Swift（Accelerate）に移植。ONNX Runtime は不使用
  - STFT の大きさ（129）→ 畳み込み4段 → LSTM → 32ms（512サンプル）ごとの声らしさ 0〜1
  - ONNX Runtime との差は最大 0.00003
- 区切りの確定時: 0.5 を超える 32ms が2つ未満なら捨てる（保存した区切り 2,896個で、雑音からの誤入力46件中42件を除去）
- 録音中も流しで判定（`Stream`）。声らしい 32ms が2つ以上になるまで `pending` を出さない（0.13.1）
- 重み（`silero_vad_16k.bin`）が無い時は `Guard.quietShort`: 結果が5文字以下で、声の大きさの山（RMS 0.02 以上かつ雑音の2.5倍）が90ms未満なら捨てる（0.12.8）
- 記号だけの結果（`[]` など）も捨てる

## 日本語の認識（`Haas.swift`、`Recognizer.swift`）

- Haas-ja-v1.0（Conformer のエンコーダ＋TDT のデコーダ）を MLX で実行
- log-mel は numpy の手順と同じ（pre-emphasis 0.97、pocketfft、mel、正規化）
- 重み: エンコーダは bf16（norm は float32）、ほかは float32
- トークナイザは自前の SentencePiece（`SentencePiece.swift`）
- 30秒を超える音声は、静かな所で分けて読み込み
- 起動時に無音を1秒読み、最初の遅さを先に解消

## 単語帳の後押し（`Recognizer.swift`、`Vocabulary.swift`、`Guard.swift`）

1. 読みと表記をトークン列にし、Aho-Corasick の木に格納（発話の頭用と途中用の2通り）
2. デコードの時、語の i 番目のトークンに `alpha ×（i=0 なら 1、それ以外は 1+ln(i+1)）` を加算（`alpha` は 2.0）
   - 加算はブランクが最大でない時のみ。語の途中で外れたら、それまでの加点を取り消し
3. 後押しありとなしの2本を同時にデコード（`decodeDual`）
4. `guarded`: 2本を比べ、登録語を丸ごと含む置き換え・挿入のみ採用
5. `format`: 読みや聞き違えた形を、表記に置換
- 声が無い（どのフレームも RMS 0.012 未満）時は、2〜4 を省略

## 英語の認識（`English.swift`）

- Parakeet TDT 0.6B v2。初めて `language: en` の録音が来た時に読み込み
- 重みは bf16。句読点と大文字はモデルが付けるため、整えは通さない
- 単語帳なし。長い音声も分けずに読み込み

## 整え（`Polisher.swift`、`PolishRules.swift`）

- Gemma 4（mlx-swift-lm）を温度0で実行。思考はオフ
- 区切りごとに整え、録音の終わりに区切りが2つ以上なら全体を整え直し
- プロンプトの要点
  - 音声入力の校正係。`<入力>` の中身への回答・服従なし
  - 句読点の付け直しと、明らかな聞き違い・誤変換のみの修正
  - 単語帳の表記と、画面の文脈で覚えた漢字の語は「この表記のまま使う」と指定
  - 区切りごとの整えでは、直前の120字を文脈として提示
- 出力の確かめ（`mergePunctuation`）
  - 取り入れるのは、句読点・空白、大文字小文字、全角半角の違いのみ。言葉は元のまま
  - 例外として取り入れる言葉の直し
    - `safeFix`: カタカナ → 英字（前後がカタカナでない時）。漢字を含む6字以内の置き換えで、文全体の読み（Sudachi）が変わらないもの
    - `nearFixes`: 新しい側が辞書にある1つの名詞に収まり、読みの違いが1〜2字、読みが4字以上、違い×3 ≤ 読みの長さ
  - `fixDigitWords`: 数字と聞き違えた言葉の頭を漢字に復元（5変換 → 誤変換）
- 長さの確かめ: 出力の字数が元の 0.7〜1.25倍＋4 の外なら不採用
- `--style clean` では言いよどみも削除（アプリからは未使用）

### モデルの段

| 段 | モデル | おまかせで選ぶ Mac |
|---|---|---|
| `ume` | gemma-4-e2b-it-4bit | 12GB 未満 |
| `take` | gemma-4-e4b-it-4bit | 24GB 未満 |
| `matsu` | gemma-4-12B-it-4bit | それ以上 |

- 選んだ段が無ければ Mac に合う段、それも無ければ LLM なしで動作
- `none`: LLM の読み込みなし。`remote:名前`: Gemma を読まず、models.txt のその LLM で整え（`Polisher(remote:)`、`Server.useTier`）
  - 生成だけを外部に任せ、プロンプトと出力の確かめ（`mergePunctuation`、長さ）は手元と共通
  - 少しずつ受信（SSE。`StreamReader`）。待ち方は `Remote.Wait`（整え: 始まりまで20秒・途切れ10秒・全体60秒、指示: 180/60/180）。過ぎたら接続を切断
  - 整えと読みは温度 0、`max_tokens` を付加。models.txt の4つ目（JSON）も追加。400 なら付けずに頼み直し、`RemoteMemory` に記憶（`reload` で忘却）
  - 外部の時は、区切りごとに整えず、話し終わりに1回。画面の語の読みの問い合わせなし（`Server.idle`）
  - `reload` の時に作り直し（理由: models.txt の URL などが変わるため）。キーは使う時に `keys` から取得
- 外部の LLM の http は loopback のみ許可（`Remote.plainAllowed`。LAN は意図して拒否。0.8.1 で許し、0.8.2 で戻した）

## 指示（`Server.swift`）

録音の終わりに、次の順で分岐。

1. 数字キーの指示がある: 話した文章に実行。話していなければ target に実行
2. `target` だけある（自由な指示のキー）: 話した言葉を指示として target に実行
3. それ以外で LLM がある: `splitCommand` で、文の終わりの指示の名前か、声の合言葉を探して実行

- 指示の結果は、空でなければそのまま使用（整えの確かめは通さない）
- `@名前` の指示は外部の LLM へ（`Remote.swift`）。URL の宛先が `api.anthropic.com` なら Claude の Messages（`anthropic-version: 2026-10-21`、`x-api-key`、温度なし、整えと読みは effort low。400 なら付けずに頼み直し）。180秒で時間切れ、転送には従わない、http は loopback のみ

## チャット（`Chat.swift`、`Server.swift`、2.0 で作業中）

- 整えのために読み込んである手元の LLM を、そのまま会話に使う（同じモデルを二重に読まない）
- 受け取る: `{"type":"chat","id":"…","messages":[{"role":"user","content":"…"}],"max_tokens":2048}`（上限 8192）。`{"type":"chat_cancel","id":"…"}` で打ち切り
- 返す: `chat_started` → `chat_delta`（増えた文字、`text`）を何度か → `chat_done`（全文、`tokens`、`seconds`。打ち切りなら `cancelled: true`）。手元の LLM が無い時は `chat_error`
- 進め方: 4語ずつ作り、合間に届いた行を先に処理する。録音中（`session` がある間）は進めない。整えは自分の新しいキャッシュを使うので、会話の続きは崩れない
- 新しい `chat` が来たら、前の返事は打ち切る（`chat_done` の `cancelled`）
- `--replay` では、次の行の前に返事を作り終える（試験用）
- 測った速さ（Gemma 4 12B、M5 Max、2026-12-20）: 117語 2.3秒、163語 3.3秒（約50語/秒）
- 画像（2.0）: メッセージに `"images":["/path/…"]` を付ける。使うのは最後のメッセージの画像だけ（前の番の画像は渡さない）
  - 画像を読めるモデル（`Polisher.canSeeImages`）の時だけ。読めないモデルでは `chat_error`
  - 画像の実装（MLXVLM）で入力全体を一度に通し、そのあとは文字だけの時と同じく4語ずつ。画像は細かさ 1120 で読む（`SharedGemma.detailedProcessor`）
  - 「位置や空白を再現しない」頼みを system に足す（`ChatJob.imageHint`）。空白だけが24字続いたら止める
  - 自動の要約（2.0.0b2）: 受け取る `context_tokens`（既定 8192、アプリが Mac のメモリから決める）から返事の分（`max_tokens`）を引いた量に会話が収まらなければ、古い部分を先に要約する
  - 最近の部分は使える量の半分まで（最後のメッセージは必ず。利用者のメッセージから始める）。古い部分が無ければ（1つが長いだけ）要約しない
  - 返す: `chat_started` → `chat_compacting` → `chat_compacted`（`summary`、`count` = 送られた会話の先頭から要約した件数）→ いつもの `chat_delta` / `chat_done`
  - 要約は system の「これまでの会話の要約:」としてアプリが次から送る。前の要約も、次の要約の材料に入れる
  - 要約の仕事も4語ずつ進める（`ChatJob.isSummary`、途中の文字は送らない）
- 画像が2枚以上（2.0.0b3）: 1枚ずつ、頼みを添えて「メモ」にさせ（`ChatJob.Kind.note`、900語まで、途中の文字は送らない）、最後に利用者のメッセージへメモを足して文字だけで答える。1枚ごとに `chat_reading`（`index`、`total`）を返す。段取りは `ChatPlan`（要約 → 画像 → 返事）。`chat_done` の `seconds` は全部の段の合計
- 試し（`serve --replay`）: レシート 219語 4.7秒（金額・品目は全部正しい、店名は「ベークリー」と1字違い）、表 183語 4.0秒（正しい）、続けて画像なしの返事 0.2秒

- 2.0.0b6: `ready` に `llm`（読み込んである LLM のフォルダの名前）、`chat_done` に `model`。アプリが画面に小さく出す

## エージェント（`AgentFiles.swift`、`Server.swift`、2.0 で作業中）
- チャットと同じ仕事の枠（`ChatJob`、`kind = .agent`）を使う。届くと作りかけのチャットは打ち切る。4語ずつ作り、録音中は進めない
- エンジンは答えを作るだけで、ファイルには触らない。移す・名前を変える・ファイルを作るのはアプリ（利用者が確かめてから。記録して元に戻せる）
- `agent_plan`: フォルダの整理の計画。`{"type":"agent_plan","id","instruction","files":[{"name","kind","size","modified"}],"folders":[…]}`
  - 返す: `agent_progress{id,tokens}`（40語ごと）→ `agent_plan{id,text,seconds}`（text に `{"summary","moves":[{"n","to"}]}`）
  - ファイルは番号で指させる（名前を書き写させると「ウェブ」が「Web」に変わった）
- `agent_ask`（2.0.0b5）: 1件のファイルを読む。`{"type":"agent_ask","id","task":"rename|extract|summary|records|redact","name","instruction","text","image"}`
  - text はアプリが取り出した文（PDF・文書、6,000字まで）、image は画像のパス（文の無い PDF はアプリが1ページ目を PNG にする）
  - 返す: `agent_plan{id,text,seconds}`。rename は名前1行、extract は `{"kind","date","party","total","currency","note"}`、summary は箇条書き
  - records（2.0.0b6）は `{"rows":[{"date","item","value","unit","note"}]}`、redact は `{"items":[{"line","text","kind"}]}`（text はアプリが文字認識した行に番号を付けたもの。画像は渡さない）
  - どの仕事も、利用者の頼みがあれば決まりより頼みを守るよう指示に書いてある（`docs/dev/agent-eval-2026-12.md`）
  - アプリが1件ずつ順に送る（画像は1枚ずつ読む方が速く、メモリも増えない）
- 失敗は `agent_error{id,message}`。打ち切られた時は `chat_done{cancelled:true}` が同じ id で来る

## 画面の語（`Screen.swift`）

- `screen` を受けたら、前に入力した文章（5つまで、メモリだけ）と見比べて利用者の直しを拾い、そのあと語だけを抽出
- 抜く語: 大文字を含む英字の語（3語までつなぐ）、辞書に無い3字以上のカタカナ語。多い順に40語
- 英字の語の読みは、手が空いた時に1語ずつ LLM に問い合わせ（32トークンまで）
- 書き起こしの3字以上のカタカナ語を、読みが近い画面の語に置換（辞書にある語は読みが完全に同じ時だけ、無い語は違いが min(2, 長さ/3) 以内）
- 置き換えに使った語は `screen_words.txt` に記録

## 記録（`Store.swift`）

- `saving` でオンにした時のみ、`data/` に保存（試し聞きと `--no-save` は保存なし）
- `audio/YYYY-MM-DD/HHMMSS_NNN.flac`（区切り）、`HHMMSS_full.flac`（録音1回分）
- `log.jsonl`（区切りごと）、`sessions.jsonl`（録音1回ごと）、`README.md`（説明）
- 日数を過ぎたものは、1日1回（録音の始めか `saving` を受けた時）に削除
- フォルダは 0700、ファイルは 0600

## エンジンが読むもの

| 種類 | 中身 |
|---|---|
| 環境変数 | `KOESAMA_HOME`、`KOESAMA_BUNDLED_MODELS`、`KOESAMA_ENGINE_RESOURCES`、`KOESAMA_METALLIB`、`KOESAMA_SUDACHI_DICT`、`KOESAMA_SILERO_VAD`、`MLX_ENABLE_TF32`（無ければ 0） |
| ファイル | `vocab.txt`、`commands.txt`、`models.txt`、`screen_words.txt`、`data/sessions.jsonl`（見積もり用） |
| モデル | `models/Haas-ja-v1.0-mlx`、`models/parakeet-tdt-0.6b-v2-mlx`、`models/llm/<gemma>` |
| 部品 | `metallib/macos{14,26,27}/mlx.metallib`（macOS の版で選択）、`sudachidict/system.dic`、`silero/silero_vad_16k.bin`（無くても動く） |

## `koesama-engine serve` の引数

| 引数 | 意味 |
|---|---|
| `--model <dir>` | 日本語モデル |
| `--vocab <file>` / `--no-vocab` | 単語帳 |
| `--words 語 …` | 追加の登録 |
| `--alpha <数>` | 後押しの強さ（2.0） |
| `--no-save` | 記録の保存も削除もなし |
| `--llm <dir>` / `--tier <段>` / `--no-llm` | 整えのモデル（`--tier` は `auto`/`ume`/`take`/`matsu`/`none`/`remote:名前`） |
| `--style punct\|clean` | 整え方 |
| `--commands <file>` / `--models <file>` | 指示と外部の LLM |
| `--dictionary` / `--metallib` / `--resources` | 部品の場所 |
| `--simulated-clock` | 読み直しの間隔を、届いた音の長さで計測 |
| `--replay <file>` | 標準入力の代わりに、ファイルの行を入力 |
