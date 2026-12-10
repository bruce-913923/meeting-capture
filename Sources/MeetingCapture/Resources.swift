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
}
