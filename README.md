# Meeting Capture

macOS 選單列小程式：線上會議開始時按「開始」，同時錄下電腦播出的聲音、在換頁時截下簡報、辨識畫面上的字幕；按「結束」後在本機轉成文字，再交給 Claude 或 Codex 依你選的整理方式寫成文章（存本機，或用你自己的 skill 寫進 Notion 等地方）。

設計理由見 [docs/design.md](docs/design.md)。

## 建置與安裝

```bash
./scripts/make-app.sh
open build/MeetingCapture.app
```

需要 macOS 14 以上（「只錄麥克風」與「開始擷取：我會發言」需要 macOS 15）。

**本機預設值（選用）**：把 `config.example.json` 複製成 `config.local.json`，填入語音模型資料夾、Python 路徑和起始的常用詞彙。`make-app.sh` 會把它打包進 app。只有在設定裡的欄位還是空白時才會帶入；路徑不存在就略過，`~` 會展開成家目錄。`config.local.json` 已經加進 `.gitignore`，不會進 git。不放這個檔也可以，直接在 app 的設定裡選路徑就好。

第一次按「開始擷取」時，系統會要求權限：

- **螢幕與系統錄音**：系統設定 › 隱私權與安全性 › 螢幕與系統錄音，勾選 Meeting Capture，然後重新打開 app。
- **麥克風**：第一次用「開始擷取：我會發言」或「只錄麥克風」時才會要。
- **語音辨識**：只有轉文字引擎選「macOS 內建」才會要。

**簽章與螢幕錄音權限**：螢幕錄音權限綁的是 app 的簽章條件。`make-app.sh` 若在鑰匙圈找到「Meeting Capture Local Signing」憑證就用它簽，簽章條件固定（識別碼＋這張憑證），改版重建不用重新授權；找不到就退回臨時簽章，每次重建都要重新授權。在別台電腦建立這張憑證：

```bash
# 產生只給本 app 用的自簽簽章憑證（10 年），匯入登入鑰匙圈
cat > /tmp/mc.cnf <<'CNF'
[req]
distinguished_name=dn
prompt=no
x509_extensions=ext
[dn]
CN=Meeting Capture Local Signing
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -keyout /tmp/mc.key -out /tmp/mc.crt -days 3650 -config /tmp/mc.cnf
openssl pkcs12 -export -legacy -inkey /tmp/mc.key -in /tmp/mc.crt -out /tmp/mc.p12 -passout pass:tmp -name "Meeting Capture Local Signing"
security import /tmp/mc.p12 -k ~/Library/Keychains/login.keychain-db -P tmp -T /usr/bin/codesign
rm /tmp/mc.*
```

`security find-identity -p codesigning` 會顯示它「未受信任」，這是自簽憑證的正常狀態，不影響簽章。

換簽章方式（或第一次用固定憑證）時，系統設定裡舊的那筆要先按「−」刪掉，再按「＋」加入新版。

## 使用前一定要知道

- **線上會議（Teams、Meet、Zoom）錄的是電腦播出的聲音，喇叭不能靜音。** 音量開到最小也錄得到，你在會議裡保持靜音也沒關係。按開始時如果偵測到靜音，app 會提供「解除靜音並調到最小音量」的按鈕。
- **你會發言，或現場有人講話**：這些聲音不會從你的電腦播出來，要連麥克風一起錄。開始時選「開始擷取：我會發言」就會兩路都錄；只是聽（研討會、直播）選「開始擷取：我只聽」。選錯了錄音中可以從選單改。麥克風錄音存在同一個會議資料夾（`mic/`）。
- **沒開會議軟體的實體會議**：用「只錄麥克風」，不截圖。
- 錄音前請讓與會者知道會議有錄音。

## 選單

| 項目 | 說明 |
|---|---|
| 開始擷取：我會發言 ›／我只聽 › | 先選你在這場會議的角色，再選要截的視窗，點了就開始。「我會發言」錄會議聲音＋你這邊的麥克風；「我只聽」只錄會議聲音，你講的話不會錄到。視窗清單：「會議軟體」列出認得的會議視窗（Teams、Zoom、Webex，或標題含會議關鍵字的瀏覽器分頁；有 Teams「彈出視窗」時選它最準）；「瀏覽器」列出其他瀏覽器視窗（網頁研討會等，截的是最前面那個分頁）；選「會議軟體」裡的視窗時，錄音中會自動跟著分享切換：你開始分享螢幕就改截那個螢幕，停止分享就切回會議視窗（同事分享的內容在裡面），所以先開錄音、之後才分享也截得到；錄音中選單第二行會寫現在截的是哪裡。開錄音時已經在分享的話，「會議軟體」最前面會多一項「你正在分享的螢幕（截整個螢幕）」，選它也一樣會自動切換；「整個螢幕」是手動指定一個螢幕從頭截到尾、不自動切換（會議室接螢幕的實體討論、或沒認出你在分享時用）；都沒有就從「其他視窗」挑 |
| 我要發言了／改成只聽（錄音中） | 選單第一行會寫現在錄的是哪些聲音（「🎙 正在錄：會議聲音＋我的麥克風」或「正在錄：只有會議聲音」），選單列圖示有錄麥克風時是麥克風圖案。開始時選錯、或會後留下來討論，用這個按鈕把麥克風加進來或拿掉，不用結束擷取 |
| 匯入錄影或錄音檔… | 選一個錄影檔（Teams 錄影的 mp4 等）或錄音檔（m4a、mp3、wav 等；錄音檔沒有畫面，只轉文字）。同名資料夾已存在會自動加 -2、-3，不會覆蓋。錄影會抽出音軌切段放 `audio/`、每隔幾秒取一張畫面做換頁判斷與字幕辨識，接著轉文字並跳出整理視窗。時間標記用影片內時間（00:00:00 起算）。1 小時影片抽畫面約 5 分鐘，轉文字另計 |
| 結束擷取 | 停止錄音與截圖，排進背景轉文字，完成後跳出整理視窗。用 Qwen3-ASR／MLX／faster-whisper 且開著「錄音中就開始轉文字」（預設開）時，錄音中已經一段一段轉好，結束後只剩最後一段。轉文字時照樣可以馬上「開始擷取」下一場；選單會多一行「背景轉文字：…」。好幾場時一場一場排隊轉。錄下一場時上一場轉好，只發通知、不跳視窗，等這場結束才一起跳出（也可以從「整理會議」先打開） |
| 整理會議 › | 列出最近 10 場（依開始時間，✓＝已有整理結果），每場一個子選單：整理…（開整理視窗）、在 Claude Code 討論（討論過就變成「繼續討論」）、重新轉文字（換引擎或改常用詞彙後重跑）、打開資料夾。更早的或別處的會議用「開啟其他會議資料夾…」 |

## 整理視窗

1. **這場會議**：會議名稱、會議說明（背景、與會者、專有名詞；存成 `notes.md`，AI 以這段為準）。錄音過程中不用填，結束後跳出整理視窗再寫。
2. **要產出什麼**：會議摘要（條列結論與討論重點，小會議）、會議紀錄（決議、待辦、各議題討論，專案會議）、分享文章（配簡報圖，技術分享）、自訂；再加「這次的額外要求」，優先於任何預設格式。
3. **放到哪裡、用哪個 AI**：只存在本機，或選一個 skill（例如寫進 Notion）；Claude 或 Codex、模型。選 skill 時，放到哪裡照 skill，內容格式照第 2 步。
4. **執行時允許使用的連線**（Claude）：列出命令列 `claude mcp list` 的連線，勾了執行階段才能用。要寫 Notion 就要勾 Notion 的連線；選了會寫 Notion 的 skill 卻沒勾，畫面會先警告。
5. AI 先看會議內容，只問它判斷不了的事（例如放哪個資料庫），再按「確認並執行」。不論放到哪裡，會議資料夾都會留一份 `summary.md`／`minutes.md`／`article.md`／`output.md`。

規劃那一步 AI 只能讀檔；執行那一步才允許寫檔、跑指令、勾選的連線，以及設定裡「額外允許的工具」。

**Notion 連線注意**：同一個服務常有兩個連線（claude.ai 網頁端的「claude.ai Notion」和本機的「plugin:engineering:notion」），執行時 AI 可能挑任一個用。勾其中一個，app 會把同服務的連線一起放行（包括 `claude mcp list` 因網址重複而沒列出的 claude.ai 版）。本機那個沒授權時：在終端機輸入 `claude`，打 `/mcp` 完成登入。工具被擋下時，結果畫面會列出被擋的完整工具名稱。

## 會議中：會議助手與討論

**會議助手**（錄音中，選單 › 打開會議助手）：一個浮在會議旁邊的小面板，可拖動、縮放，結束擷取時自動收起。

- 上面是重點：「目前結論與待確認」（待確認的標橘色）＋各時段重點。打開時先把到目前為止的內容整理一次，之後逐字稿每多 5 分鐘新內容就增量整理一次（只送新的部分和上一版結論），右上角的重新整理鈕可以馬上更新。
- 下面是可收合的討論區：直接問「他剛剛說的第二個方案是什麼？」，或按快捷鈕（剛剛 5 分鐘講了什麼、還沒結論的事、有人提到我嗎）。回答附時間點。
- 文字來源是錄音中的即時逐字稿（需要「錄音中就開始轉文字」）；沒有逐字稿時退回會議軟體字幕。
- 只把文字交給 AI、不給工具，模型在設定 › 會議助手（Claude 預設 haiku）。「有人提到我嗎」要先在設定填你的名字。
- 結果存在會議資料夾的 `assistant.md`／`assistant.json`，之後整理或討論都看得到。

**在 Claude Code／Codex 討論這場會議**（錄音中的選單、整理視窗上方）：開一個終端機視窗，切到會議資料夾、啟動 `claude`（或 `codex`），帶一段開場說明（資料夾裡有哪些檔、回答要附時間點），之後就像平常用 Claude Code 一樣對話，也可以叫它改檔案、寫進 Notion。會議中開的話會提醒它每次回答前重讀最新的即時逐字稿。會後從選單 › 整理會議 › 某一場 › 在 Claude Code 討論（整理視窗上方也有按鈕）。討論過的會議按鈕會變成「繼續討論」，接著上次的對話（`claude --continue`／`codex resume --last`）；想從頭來，在對話裡打 `/clear`。

## 常用詞彙（人名、專有名詞）

設定 › 常用詞彙，一行一個；直接打詞就好；知道常被聽錯成什麼的，寫成 `小名、曉明 > 曉銘`（錯的在左、對的在右；`>` 也可寫 `->`、`=>`、`→`；反方向寫成 `曉銘 <- 曉明` 也可以）。錯字之間用頓號或逗號分開；空白算在錯字裡，`human inner loop > human in the loop` 是一個錯字。會用在三個地方：

1. 轉文字時當提示詞給語音模型（模型吃得下的長度有限，依表上順序取到約 120 字，越前面越優先）（Breeze／MLX 每 30 秒一個視窗都補上，不只開頭；faster-whisper 用 hotwords）。
2. 轉完把箭頭左邊的錯字換成右邊（所有引擎都有）。英文錯字只換完整的詞、不分大小寫（`麥肯 c` 不會換到 sync 裡的 c）；中間的空白有沒有都算；原本就寫對的地方不動。錯字別寫成常見詞，否則會誤換。
3. 整理時交給 AI 當專有名詞依據。

**提示放哪些詞**：標題含「人名」或「固定」的那一區（例如 `# 人名`）每次都排最前面；其他詞依最近 5 場會議「被換掉的次數×3＋出現次數」自動挑，放到約 120 字為止。設定裡按「看下一場會給語音模型哪些詞」可以預覽。每場被換掉的次數記在會議資料夾的 `glossary-fixes.json`。

**自己累積**：AI 整理完，結果畫面會列出「AI 認為逐字稿聽錯的詞」（例如 `笑名 > 曉銘`），預設全勾，取消常見詞後按「加入常用詞彙」。人名會加進人名區，同一個正確詞已有那行就把錯字補上去。

只影響之後轉的文字，舊會議要按「重新轉文字」。注意：提示詞會把近音的名字拉向表上的寫法，表上沒有的同音名字可能被誤寫成表上的人。

## 轉文字引擎

設定 › 轉文字，選好後按「用一段中文測試音檔試跑」確認能用。

為什麼推薦 Qwen3-ASR：2026-12 拿 8 場真實會議各 10 分鐘回測（不餵詞表，AI 只看文字盲評、每 2 分鐘一格、滿分 5），Qwen3-ASR＋OpenCC 平均 4.03、Breeze-ASR-25 2.92，而且沒有出現同一個詞不斷重複。台灣微調版 TEA-ASR-1.1 術語較準，但常整段漏掉，暫不採用。

Qwen3-ASR 的 Python 環境建法（放在 Application Support，跟 app 設定放一起）：

```bash
python3.13 -m venv ~/Library/Application\ Support/MeetingCapture/qwen-venv
~/Library/Application\ Support/MeetingCapture/qwen-venv/bin/pip install "mlx-audio[stt]==0.5.0" opencc-python-reimplemented
```

| 引擎 | 需要什麼 |
|---|---|
| Qwen3-ASR（推薦） | Apple Silicon；模型填 Hugging Face 名稱 `mlx-community/Qwen3-ASR-1.7B-8bit`（第一次會自動下載）或本機資料夾＋裝了 `mlx-audio[stt]`、`opencc-python-reimplemented` 的 Python。約 30 秒在講話停頓處切一段辨識，再用 OpenCC `s2tw` 轉台灣繁體（只換字形、不改用詞），常用詞彙當 hotwords |
| MLX Whisper | Apple Silicon；模型資料夾（例如 Breeze-ASR-25 MLX）＋裝了 `mlx_whisper` 的 Python |
| faster-whisper | CTranslate2 模型資料夾＋裝了 `faster_whisper` 的 Python |
| 自訂指令 | 任何能吃音檔吐文字的工具，例如 `whisper-cli -m {model} -f {audio} -otxt -of {out}` |
| macOS 內建 | 不用裝任何東西，準確度較低 |

## 會議資料夾

預設在 `~/MeetingCapture/<日期>-<時間>-<標題>/`：

- `audio/`：電腦播出的聲音，每 10 分鐘一段 m4a；旁邊同名的 `.txt` 是這段的轉文字結果（錄音中每段完成就先轉，結束後不重轉；「重新轉文字」會清掉重轉）
- `mic/`：麥克風錄音（選「我會發言」、錄音中加進麥克風，或「只錄麥克風」才有）
- `frames/`：換頁時整個視窗的原圖
- `slides/`：自動切出的簡報區；`slides/index.json` 記錄哪些頁切不出來、只存了原圖
- `captions.txt`：畫面字幕辨識（附時間）
- `transcript.txt`、`transcript-mic.txt`：轉文字結果
- `live/`、`live-transcript.txt`：只在錄音中存在。每 2 分鐘一份、前後重疊 5 秒的草稿音檔與拼好的即時逐字稿（會議助手用），正式逐字稿轉好後自動刪除
- `notes.md`：你寫的會議說明；`request.md`：上次的整理要求
- `assistant.md`、`assistant.json`：會議助手的重點與討論紀錄
- `.discussion`：開過「在 Claude Code／Codex 討論」的標記
- `summary.md`／`minutes.md`／`article.md`／`output.md`：依產出類型留在本機的整理結果

## 開發用命令列

```bash
APP=build/MeetingCapture.app/Contents/MacOS/MeetingCapture
$APP --cli test-transcribe
$APP --cli skills
$APP --cli import <影片檔>    # 匯入錄影或錄音檔，印出建立的會議資料夾
$APP --cli mcp            # 列出命令列 claude 的連線與工具名稱前綴
$APP --cli plan <會議資料夾> [builtin|SKILL.md 路徑] [claude|codex]
$APP --cli execute <會議資料夾> <skill> <provider> '<答案 JSON>'
$APP --cli live <會議資料夾>        # 模擬錄音中：轉草稿與段落，印出即時逐字稿
$APP --cli assistant <會議資料夾> [問題]   # 會議助手整理一次（會呼叫 AI），可再問一題
$APP --cli discuss-script <會議資料夾> [替代執行檔]   # 只產生討論用的終端機腳本，不開視窗
```

## 已知限制與待做

- 講者分離（同一支麥克風有多人輪流說話時分出 A、B、C）尚未實作，規劃做成可替換的模組。
- 命令列的 `claude` 要自己登入並授權 Notion 連線，桌面 app 的連線不共用。
