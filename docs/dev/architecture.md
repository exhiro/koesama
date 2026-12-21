# しくみ

[目次](../README.md)

## 2つのプロセス

| | アプリ | エンジン |
|---|---|---|
| 中身 | メニューバー、設定、キー、マイク、文字の入力、画面の読み取り | 音声認識、単語帳、整え、指示、画面の語、記録 |
| 言語 | Swift（AppKit、SwiftUI） | Swift（MLX）、C/C++（pocketfft）、Rust（Sudachi） |
| 場所 | `app/Sources/haas2me-app/` | `engine/Sources/` |
| 実行ファイル | `haas2me-app` | `koesama-engine serve` |

- アプリがエンジンを子プロセスとして起動（`EngineProcess.swift`）
- やりとりは標準入出力。1行に JSON 1つ。ネットのポートの開放なし
- エンジンの標準出力は JSON 専用。部品のログは標準エラーへ（アプリのログに記録）
- エンジンの起動は、日本語の音声認識モデルがそろってから。そろうまではアプリのみ動作
- ファイルの文字起こし（0.12.0 から）は、もう1つのエンジン `koesama-engine transcribe-file - - --progress --tier <段>` を、その間だけ起動（`FileTranscribe.swift`）。2.0.0b10 から、音声は標準入力へ流し、結果は標準出力の1行（`{"type":"result"}`）で受ける。平文の一時ファイルを作らない
- 録音の文字起こし（2.0.0b10、作りかけ）は `koesama-engine transcribe-stream`。枠で区切った PCM を標準入力で受け、区間ごとの文を標準出力で返す
- チャットとエージェントの画像は、エンジンへ `image_data`（base64）で渡す（2.0.0b10。暗号化して置いた画像を平文のファイルにしない）
  - 標準出力に進み具合を1行の JSON（`{"type":"progress","stage","done","total","latest","polish"}`、最後に `{"type":"done"}`）。結果は JSON のファイル、途中までの文章は `<結果>.partial.txt`
  - 音声入力の間は SIGSTOP、録音の2秒後に SIGCONT。止める時は終了（SIGTERM）
  - 起動の形と環境は `serve` と同じ（`EngineProcess.configure`）

## 起動のしかた

| 形 | エンジン | 環境 |
|---|---|---|
| 配る形（`make-dist.sh`） | `.app/Contents/Resources/engine/koesama-engine serve --tier <段>` | PATH、LANG、HOME、USER、LOGNAME、TMPDIR、`KOESAMA_HOME` のみを渡す |
| 開発の形（`make-app.sh`） | `<root>/engine/.build/release/koesama-engine serve --resources <root>/engine/.deps` | 全部受け継ぎ、`KOESAMA_HOME` を追加 |

- 開発の形の root は、`HAAS2ME_ROOT` → Info.plist の `Haas2meRoot` → 実行ファイルと今のフォルダから上へ8階層、の順に探索
- データの置き場（`KOESAMA_HOME`）: 配る形は `~/Library/Application Support/KoeSama`、開発の形はプロジェクトのフォルダ
- 識別子: 配る形は `com.exhiro.koesama`、開発の形は `haas2me-app`。別のアプリ扱い
- **2つの同時起動は禁止**（録音と入力が二重になるため）

## アプリ → エンジン

| type | 中身 | 意味 |
|---|---|---|
| `start` | `trial`?、`language`（`ja`/`en`） | 録音の開始。`trial` は「言ってみる」 |
| `audio` | `pcm`（base64） | 16kHz・モノラル・16bit LE の PCM。録音中のみ使用 |
| `screen` | `text` | 入力先の窓の文字（録音の始めに1回） |
| `stop` | `target`?、`instruction`?、`command`?、`edit`? | 録音の確定（下を参照） |
| `cancel` | | 録音の破棄 |
| `reload` | | vocab / commands / models / screen_words の読み直し |
| `llm` | `tier` | 整えのモデルの入れ替え（古いものを手放してから読み込み）。`auto`/`ume`/`take`/`matsu`/`none`/`remote:名前` |
| `saving` | `on`、`days` | 録音の保存の有無と日数 |
| `recordings_delete` | | 保存した記録の削除 |
| `screen_forget` | | 画面の語をすべて忘却 |
| `repolish` | `text` | 直前の文の、整える前の形を今の設定で整え直す（0.10.0。送った後の印のメニュー）。録音中は無視 |
| `instruct` | `text`、`instruction`、`command`? | 直前の文に指示を実行（0.12.8。印のメニューの「指示で書き換える」）。録音中は無視 |
| `keys` | `keys`（名前 → API キー） | 外部の LLM のキー。毎回すべてを入れ替え |
| `quit` | | 終了 |

`stop` の形:

| 付けるもの | 場面 |
|---|---|
| なし | ふつうの音声入力 |
| `target` | 編集モードのキー（旧「自由な指示のキー」）。話した言葉を指示として target に実行 |
| `edit: true`＋`instruction`＋`command`＋`target` | 編集モード中の数字キー（0.11.0）。いつも target に実行し、話した言葉は「追加の指示」として付加 |
| `instruction`＋`command`（＋`target`） | 数字キー。話した文章に実行。話していなければ target に実行 |

## エンジン → アプリ

| type | 中身 | いつ |
|---|---|---|
| `ready` | `words`、`commands`（`trigger`、`instruction`、`model`?） | 起動時、`reload` と `llm` の後 |
| `update` | `settled`、`pending`、`stable`、`model_ms`、`command`?、`body`?、`free`? | 認識の途中経過 |
| `polishing` | `text`、`command`、`model`?、`estimate` | 録音の終わり、LLM の処理の開始時 |
| `progress` | `text`、`thinking` | 外部の LLM の途中の答え（0.1秒に1回まで。`thinking` は考えた字数） |
| `stopped` | `text`、`raw`、`phrases`、`mode`、`on_target` | 録音1回の結果 |
| `heard` | `plain`、`text` | 「言ってみる」の結果（句読点なし） |
| `repolished` | `text` | `repolish` の結果（整えが通らなければ元のまま） |
| `instructed` | `text` | `instruct` の結果（失敗は空） |
| `error` | `message` | |

- `settled`: 確定して整え済みの区切りをつないだもの
- `pending`: 今話している区切りの、読み直しの結果
- `stable`: 前の `pending` と先頭が何文字同じか。アプリは、ここまでを変わらないものとして表示可
- `command`/`body`: 今の文章が、声の合言葉や指示の名前で終わっている時
- `mode`: `raw`（整えなし）、`polish`（整えた）、`command`（指示を実行した）、`instruct`（話した言葉を指示として実行した）
- `estimate`: 過去の実績から見積もった秒数（`data/sessions.jsonl` の `timing`）。アプリは0.7秒以上なら「考え中」を表示
- 知らない type、読めない JSON には `error` を返却
- 声の無い区切り（Silero VAD で 0.5 を超える 32ms が2つ未満。0.12.9）は捨て、`pending` を空にした `update` を送る。重みが無い時は、短く静かな結果だけを捨てる（0.12.8）
- `pending` の読み直しは、前回から声が増えた時だけ（0.14.1）

## アプリの中の流れ（音声入力1回）

1. ホットキー（`Hotkey.swift`）の押下 → `start` を送り、マイク（`Audio.swift`）を開く
2. 画面の文脈がオンなら、別のスレッドで前面の窓の文字を読み（`ScreenText.swift`）、`screen` を送る
3. マイクの音を 16kHz に変えて `audio` で送る。`update` を受けて、カーソルの近くに表示する（`Popup.swift`）
4. 録音中のみ、Esc・E・数字キーを横取り（`KeyTap.swift`。アクセシビリティの許可が必要）
5. キーを離して0.3秒後に `stop` を送る
6. `stopped` を受けて、入力先を見分け（`Inserter.swift`）、文字を送る。入れられない時は札（`KeepCard.swift`）かクリップボード

## アプリの確かめ用の指定

アプリを起動せず、部品だけを動かして確認。知らない `--` の指定は、起動せずにエラーで終了（理由: 二重起動を防ぐため）。

| 指定 | すること |
|---|---|
| `--selftest <a.wav> [エンジンの引数…]` | マイクを使わず、ファイルをエンジンに流して結果を出力（`--no-save`） |
| `--downloadcheck <置き場>` | 日本語の音声認識モデルを、アプリと同じ処理で取得して確認 |
| `--rootcheck` | データの置き場とエンジンの場所を出力 |
| `--miccheck` | マイクの一覧、Mac の設定のマイク（`*`）、選んだマイクを出力（録音なし） |
| `--uninstallcheck` | 「取り除く」で消すものを出力（削除なし） |
| `--configcheck <フォルダ> [URL]` | 設定ファイルを読んで出力（**書き直すため、コメントが消える**） |
| `--settingscheck <フォルダ> <out.png> [項目]` | 設定の画面を画像に出力 |
| `--maincheck <フォルダ> <out.png> <画面> [履歴の置き場]` | メインの窓を画像に出力 |
| `--markcheck <文字>` | 送った後の印の位置を、今の前面のアプリで計算して出力（印は出さない）。`MARK_APP=<識別子>` で、前面でないターミナルでも計算 |
| `--previewcheck <出力.png> <ファイル>` | チャットに付けたファイルを見る窓の中身を写す（PDF・画像・文書）|
| `--filecheck <音声か動画>` | ファイルの文字起こしを1本通して結果を出力（残した書き起こしは削除）。環境変数 `TIER`、`PAUSE_AT`・`STOP_AT`（秒）で段・一時停止・止めるを試せる |
| `--onboardingcheck <out>` | 初めての案内の全段を画像に出力 |
| `--iconcheck` / `--keepcheck` / `--thinkingcheck` / `--badgecheck` / `--listcheck` / `--wavecheck` / `--dustcheck` `<out>` | 表示の部品を画像に出力 |
| `--popupcheck` | 長い文字の切り詰め方を出力 |
| `--makeicon <out.png>` | 1024px のアイコンを書き出し（ビルドで使用） |

## アプリの設定（UserDefaults）

| キー | 中身 | 最初の値 |
|---|---|---|
| `dictateKey` | 音声入力のキー（`rightOption`/`rightControl`/`rightShift`/`fn`、隠しで `rightCommand`） | `rightOption` |
| `commandKey` | 編集モードのキー（`none` か上と同じ値。旧「自由な指示のキー」） | `none` |
| `holdMode` | 押している間だけ録音 | `true` |
| `microphone` / `microphoneName` | 使うマイクの UID と名前（空なら Mac の設定に従う） | 空 |
| `dismissStyle` | 閉じるときの動き（`mist`/`float`/`zip`/`none`） | `mist` |
| `llmTier` | 整えのモデル（`auto`/`ume`/`take`/`matsu`/`none`/`remote:名前`） | `auto` |
| `mainLanguage` | ふだんの言語（`ja`/`en`） | `ja` |
| `keepLanguage` | 切り替えたままにする | `false` |
| `screenWords` | 画面の文脈 | `true` |
| `saveRecordings` | 録音の保存 | `false` |
| `recordingDays` | 保存の日数（0 は消さない） | `30` |
| `typeAnywayApps` | 「入力」ボタンで覚えたアプリの識別子 | 空 |
| `popupPlace` | 録音中の小窓の出す場所（`bottom`/`caret`。0.14.0） | `bottom` |
| `afterMarkShow` / `afterMarkSeconds` | 送った後の印を出すか / 出しておく秒数（2/3/5/10） | `true` / `3` |
| `appearance` | 外観（`system`/`light`/`dark`。0.12.2） | `system` |
| `dashTheme` | ダッシュボードの色（`violet`/`ocean`/`forest`/`sunset`/`graphite`。0.13.0） | `violet` |
| `dashFontScale` | ダッシュボードの文字の倍率（0.9/1.0/1.15/1.3） | `1.0` |
| `historyEnabled` / `historyDays` / `historyImported` | 入力の履歴を残すか / 消すまでの日数 / 今までの記録を取り込んだか（0.9.0） | `true` / 0（消さない）/ `false` |
| `onboardingDone`、`onboardingStep2`、`modelGuideDone`、`launchAtLoginDecided` | 案内とログイン項目の進み具合（`onboardingStep2` は5段の番号。0.14 までの8段の `onboardingStep` は初回に読み替え） | |
