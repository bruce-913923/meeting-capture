import Foundation

/// 內嵌的腳本與規則；執行時寫到 Application Support，避免 .app 打包資源的麻煩。
enum Resources {
    static var dir: URL {
        let d = Settings.fileURL.deletingLastPathComponent().appendingPathComponent("resources")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @discardableResult
    static func write(name: String, content: String) -> URL {
        let url = dir.appendingPathComponent(name)
        try? content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static let transcribePy = #"""
import argparse, os, re, sys, datetime

ap = argparse.ArgumentParser()
ap.add_argument("--engine", required=True)
ap.add_argument("--model", required=True)
ap.add_argument("--language", default="zh")
ap.add_argument("--audio-dir")
ap.add_argument("--out")
# 逐檔模式：每個音檔轉完寫在旁邊的同名 .txt（錄音中每段完成就先轉，結束後不用重轉）
ap.add_argument("--files", nargs="*")
ap.add_argument("--hint", default="")   # 常用詞彙，用「、」分隔
a = ap.parse_args()
HINT = a.hint.strip()

if a.engine == "mlx" and HINT:
    # mlx_whisper 的 initial_prompt 只對每個檔案的第一個 30 秒視窗有效
    # （condition_on_previous_text=False 時之後的提示會被清空），
    # 所以改在每次解碼時，提示是空的就補上常用詞彙，整段錄音都吃得到
    import mlx_whisper
    _t = sys.modules["mlx_whisper.transcribe"]
    _DO = _t.DecodingOptions
    def _with_hint(**kw):
        if not kw.get("prompt"):
            kw["prompt"] = HINT
        return _DO(**kw)
    _t.DecodingOptions = _with_hint

if not a.files:
    if not a.audio_dir or not a.out:
        sys.exit("need --files or --audio-dir/--out")
    files = sorted(f for f in os.listdir(a.audio_dir) if f.endswith(".m4a"))
    if not files:
        sys.exit("no audio files")

def base_clock(name):
    try:
        return datetime.datetime.strptime(name[:6], "%H%M%S")
    except ValueError:
        return datetime.datetime(2000, 1, 1)

def segments(path):
    if a.engine == "mlx":
        import mlx_whisper
        r = mlx_whisper.transcribe(path, path_or_hf_repo=a.model, language=a.language,
                                   task="transcribe", temperature=0.0, condition_on_previous_text=False)
        for s in r["segments"]:
            yield s["start"], s["text"]
    elif a.engine == "faster-whisper":
        from faster_whisper import WhisperModel
        global _fw
        try:
            _fw
        except NameError:
            _fw = WhisperModel(a.model, device="auto", compute_type="auto")
        segs, _ = _fw.transcribe(path, language=a.language, vad_filter=True, condition_on_previous_text=False,
                                 hotwords=HINT or None)
        for s in segs:
            yield s.start, s.text
    elif a.engine == "qwen3":
        yield from qwen3_segments(path)
    else:
        sys.exit("unknown engine " + a.engine)

# Qwen3-ASR（mlx-audio）：2026-12 用 8 場會議盲評，比 Breeze 讀得懂、沒有重複
# 做法：約 30 秒在講話停頓處切一段 → 辨識 → OpenCC s2tw 轉台灣繁體（只換字形、不改用詞）
_q = {}
def _qwen3():
    if "m" not in _q:
        from mlx_audio.stt.models.qwen3_asr import qwen3_asr
        qwen3_asr.Qwen3ASRModel.model_quant_predicate = lambda self, p, m: True
        from mlx_audio.stt.utils import load_model
        import opencc
        _q["m"] = load_model(a.model)
        _q["cc"] = opencc.OpenCC("s2tw")
    return _q["m"], _q["cc"]

def _decode(path, sr=16000):
    import subprocess, shutil, numpy as np
    ff = shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"
    raw = subprocess.run([ff, "-v", "error", "-i", path, "-f", "f32le", "-ac", "1", "-ar", str(sr), "-"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype=np.float32)

def _cuts(x, sr, lo=20.0, hi=40.0, frame=0.1):
    import numpy as np
    f = int(sr * frame)
    e = np.array([np.sqrt(np.mean(x[i:i + f] ** 2) + 1e-12) for i in range(0, len(x), f)])
    dur = len(x) / sr; cur = 0.0; out = []
    while dur - cur > hi:
        i, j = int((cur + lo) / frame), int((cur + hi) / frame)
        end = (i + int(np.argmin(e[i:j]))) * frame
        out.append((cur, end)); cur = end
    if dur - cur > 0.5:
        out.append((cur, dur))
    return out

_LOOP = re.compile(r"(.{1,8}?)\1{3,}")
_SENT = re.compile(r"[^。！？!?]+[。！？!?]?")
def qwen3_segments(path):
    m, cc = _qwen3()
    sr = 16000
    x = _decode(path, sr)
    lang = {"zh": "Chinese", "en": "English", "ja": "Japanese"}.get(a.language, "Chinese")
    words = [w for w in re.split(r"[、,，\s]+", HINT) if w][:60]
    for s, e in _cuts(x, sr):
        kw = dict(language=lang, max_tokens=int((e - s) * 8) + 64)
        if words:
            kw["hotwords"] = words
        text = cc.convert(m.generate(x[int(s * sr):int(e * sr)], **kw).text.strip())
        text = _LOOP.sub(r"\1", text)   # 保險：萬一卡住重複，只留一次
        parts = [p.strip() for p in _SENT.findall(text) if p.strip()]
        total = sum(len(p) for p in parts) or 1; acc = 0
        for p in parts:   # 句子時間依字數在這段裡平均分配（大約值）
            yield s + (e - s) * acc / total, p
            acc += len(p)

def lines(path):
    t0 = base_clock(os.path.basename(path))
    last = None
    for start, text in segments(path):
        text = text.strip()
        if not text or text == last:   # 模型在靜音時常重複同一句
            continue
        if HINT and len(text) > 4 and text.strip("、，。 ") in HINT:   # 靜音時把提示詞念出來
            continue
        last = text
        ts = (t0 + datetime.timedelta(seconds=start)).strftime("%H:%M:%S")
        yield f"[{ts}] {text}\n"

if a.files:
    for path in a.files:
        out = os.path.splitext(path)[0] + ".txt"
        with open(out + ".tmp", "w", encoding="utf-8") as fh:
            fh.writelines(lines(path))
        os.replace(out + ".tmp", out)   # 寫完才換名，沒轉完的不會被當成已轉好
        print("done", path, flush=True)
else:
    with open(a.out, "w", encoding="utf-8") as out:
        for f in files:
            out.writelines(lines(os.path.join(a.audio_dir, f)))
            out.flush()
            print("done", f, flush=True)
"""#

    /// 分人逐字稿：MOSS-Transcribe-Diarize（mlx-audio）一次做轉文字、分人、標時間。
    /// 2026-12-16 實測：會議室一支麥克風、線上會議其他人，人數都分對；FluidAudio 會把不同人併成一個、Sortformer 上限 4 人。
    /// 這支腳本只負責「樣本＋這個音檔」接起來交給模型；誰是誰由 SpeakerStitcher 決定。
    static let diarizePy = #"""
import argparse, json, os, re, shutil, subprocess, sys, time, wave

ap = argparse.ArgumentParser()
ap.add_argument("--model", required=True)
ap.add_argument("--job", required=True)   # {"audio": 音檔, "start": 從第幾秒開始, "anchors": [{"speaker": 1, "pieces": [{"file", "start", "end"}]}], "hotwords": [常用詞彙], "work": 暫存資料夾}
ap.add_argument("--out", required=True)
a = ap.parse_args()

import numpy as np

SR = 16000
FF = shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"

def decode(path, start=None, end=None):
    cmd = [FF, "-v", "error"]
    if start is not None:
        cmd += ["-ss", f"{start:.3f}"]
    if end is not None:
        cmd += ["-t", f"{end - (start or 0):.3f}"]
    cmd += ["-i", path, "-f", "s16le", "-ac", "1", "-ar", str(SR), "-"]
    return np.frombuffer(subprocess.run(cmd, capture_output=True, check=True).stdout, dtype=np.int16)

def gap(sec):
    return np.zeros(int(sec * SR), dtype=np.int16)

job = json.load(open(a.job, encoding="utf-8"))

# 開頭先放每個人的聲音樣本：同一個人的幾句之間停 0.2 秒，換人停 0.8 秒
parts, windows, n = [], [], 0
for an in job.get("anchors", []):
    w0, got = n / SR, False
    for p in an["pieces"]:
        try:
            x = decode(p["file"], p["start"], p["end"])
        except Exception:
            continue
        if len(x) < SR // 2:
            continue
        parts += [x, gap(0.2)]; n += len(x) + int(0.2 * SR); got = True
    if got:
        windows.append({"speaker": an["speaker"], "start": w0, "end": n / SR})
        parts.append(gap(0.8)); n += int(0.8 * SR)
prefix = n / SR

body = decode(job["audio"], float(job.get("start") or 0) or None)   # 模型上一輪沒轉完時，從停住的地方開始
audio = np.concatenate(parts + [body]) if parts else body
result = {"prefix": prefix, "windows": windows, "segments": [], "duration": len(body) / SR, "lastSound": 0.0}

def finish():
    with open(a.out, "w", encoding="utf-8") as fh:
        json.dump(result, fh, ensure_ascii=False)
    print("done", job["audio"], flush=True)
    sys.exit(0)

# 沒聲音的地方不能交給模型：實測整段無聲（喇叭靜音、線上會議沒人講話）的音檔，模型會自己編出一句話重複上百次
SILENT_DB = -60.0   # 講話時每 0.1 秒的音量約 -20～-40 dB，數位無聲約 -90 dB
def frames_db(x, frame=0.1):
    f = int(SR * frame)
    k = len(x) // f
    if k == 0:
        return np.array([-120.0])
    e = np.sqrt(np.mean(x[:k * f].astype(np.float32).reshape(k, f) ** 2, axis=1))
    return 20 * np.log10(np.maximum(e, 1e-3) / 32768.0)

BODY_DB = frames_db(body)
if len(body) < SR // 2 or BODY_DB.max() < SILENT_DB:   # 不到半秒，或整段沒聲音
    finish()
# 最後有聲音的時間：模型轉到的地方比這裡早很多，就是沒轉完（外面會從停住的地方接著跑）
result["lastSound"] = float((np.nonzero(BODY_DB >= SILENT_DB)[0][-1] + 1) * 0.1)

LEVEL = frames_db(audio)
def has_sound(start, end):
    i = int(start / 0.1)
    seg = LEVEL[i:max(int(end / 0.1), i + 1)]
    return len(seg) > 0 and float(seg.max()) >= SILENT_DB

wav = os.path.join(job.get("work") or os.path.dirname(a.out), "in.wav")
with wave.open(wav, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR); w.writeframes(audio.tobytes())

from mlx_audio.stt.utils import load_model
from mlx_audio.stt.models.moss_transcribe_diarize.moss_transcribe_diarize import DEFAULT_PROMPT
import opencc

# 一個詞裡可以有空白（human in the loop）：詞由外面切好傳進來，這裡不再切
words = [str(w).strip() for w in job.get("hotwords", []) if str(w).strip()][:60]
HINT = "、".join(words)
# 講得很密的會議室 10 分鐘約 5,700 個 token（每秒 9.4 個）；上限抓寬，免得尾巴被切掉
CAP = int(len(audio) / SR * 25) + 512

def stuck(tokens, tail=64, period=8):
    """最後 tail 個 token 是同一小段（最長 period 個 token）一直重複：模型卡住了。回傳那一小段的長度，沒卡住回 0"""
    if len(tokens) < tail + period:
        return 0
    for p in range(1, period + 1):
        if tokens[-tail:] == tokens[-tail - p:-p]:
            return p
    return 0

def drop_loop(tokens, p):
    """把結尾重複的那一串整個拿掉，只留前面正常的"""
    i = len(tokens) - p
    while i - p >= 0 and tokens[i - p:i] == tokens[i:i + p]:
        i -= p
    return tokens[:i]

def run_model(model):
    """邊產生邊看有沒有卡在重複同一個字。實測吵雜的錄音會卡住，不停下來就會把 token 用完、白跑六分鐘。
    卡住就停，外面會從停住的地方接著跑。回傳 (每一句, 有沒有卡住)"""
    try:
        from mlx_audio.lm.sample_utils import make_sampler
        from mlx_audio.stt.utils import merge_hotwords
        # 給常用詞彙時要連預設的提示一起給，否則「標出說話者」的指示會被蓋掉，輸出就沒有分人
        prompt = merge_hotwords(DEFAULT_PROMPT, words) if words else None
        tokens, loop = [], 0
        for token, _ in model.stream_generate(wav, max_tokens=CAP, sampler=make_sampler(0.0), prompt=prompt):
            tokens.append(int(token))
            if len(tokens) % 16 == 0:
                loop = stuck(tokens)
                if loop:
                    break
        if loop:
            tokens = drop_loop(tokens, loop)
        text = model._tokenizer.decode(tokens, skip_special_tokens=True).strip()
        return model._parse_segments(text, len(audio) / SR), bool(loop)
    except (AttributeError, TypeError, ImportError):
        # mlx-audio 換版、內部介面不一樣時退回一次跑完（卡住時會比較久，但結果一樣由外面接著跑）
        kw = dict(max_tokens=CAP, temperature=0.0)
        if words:
            kw.update(prompt=DEFAULT_PROMPT, hotwords=words)
        return (getattr(model.generate(wav, **kw), "segments", None) or []), False

model = load_model(a.model)
cc = opencc.OpenCC("s2tw")   # 模型輸出簡體；只換字形、不改用詞
t0 = time.time()
segments, result["stuck"] = run_model(model)
result["seconds"] = round(time.time() - t0, 1)

_LOOP = re.compile(r"(.{1,8}?)\1{3,}")
_TAG = re.compile(r"\[(?:S\d+|\d+(?:\.\d+)?)\]")
for s in segments:
    label = s.get("speaker_id") or "S00"
    text = (s.get("text") or "").strip()
    if text.startswith(f"[{label}]"):
        text = text[len(label) + 2:].strip()
    text = _TAG.sub("", text).strip()   # 只有底噪時模型會回一段沒有字的「[0.00][S01][60.00]」，標記不能當成內容
    text = _LOOP.sub(r"\1", cc.convert(text))   # 保險：萬一卡住重複，只留一次
    if not text or not has_sound(float(s.get("start", 0)), float(s.get("end", 0))):
        continue
    if HINT and len(text) > 4 and text.strip("、，。 ") in HINT:   # 靜音時把提示詞念出來
        continue
    result["segments"].append({"start": float(s.get("start", 0)), "end": float(s.get("end", 0)), "label": label, "text": text})
finish()
"""#
}
