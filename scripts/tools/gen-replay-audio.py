#!/usr/bin/env python3
"""生成贡献回顾的短音频，写入 entry/src/main/resources/rawfile/replay-audio/*.ogg。

声音跟着画面走：每位贡献者登场是一个五声音阶的音，拼合是一道上行的扫频，完成是低频一击加大和弦，
手指划过有沙沙声，点人有玻璃叮声。音色和时间轴见设计稿「回顾 · 声音设计」。
只依赖 numpy 和 ffmpeg（用 ffmpeg 自带的 vorbis 编码器）。运行：python3 scripts/tools/gen-replay-audio.py
"""
import math
import pathlib
import subprocess
import sys
import tempfile
import wave

import numpy as np

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
OUT = ROOT / "entry/src/main/resources/rawfile/replay-audio"
SR = 24000

PENT = [72, 74, 76, 79, 81]
NOTE_MIDI = [PENT[i % 5] + 12 * min(1, i // 5) for i in range(10)]
CHORDS = [[48, 55, 64, 71, 74], [52, 59, 64, 67, 71], [53, 60, 64, 69, 72], [55, 62, 66, 69, 74]]
PING_MIDI = [72, 76, 79, 83, 84, 88]


def hz(m: float) -> float:
    return 440.0 * 2 ** ((m - 69) / 12)


def t_axis(sec: float) -> np.ndarray:
    return np.arange(int(sec * SR)) / SR


def echo(x: np.ndarray, delay: float = 0.34, feedback: float = 0.34, wet: float = 0.3, tail: float = 1.0) -> np.ndarray:
    """简单回声：一路延迟反馈，给拨弦一点空间感。"""
    d = int(delay * SR)
    out = np.concatenate([x, np.zeros(int(tail * SR))])
    wetbuf = np.zeros_like(out)
    for k in range(1, 6):
        start = d * k
        if start >= len(out):
            break
        seg = x * (feedback ** (k - 1)) * wet
        end = min(len(out), start + len(seg))
        wetbuf[start:end] += seg[: end - start]
    return out + wetbuf


def exp_env(n: int, attack: float, decay: float) -> np.ndarray:
    t = np.arange(n) / SR
    a = np.minimum(1.0, t / max(attack, 1e-4))
    return a * np.exp(-t / decay)


def sine(freq, n):
    t = np.arange(n) / SR
    return np.sin(2 * math.pi * freq * t)


def pluck(m: float, dur: float = 1.1, vol: float = 1.0) -> np.ndarray:
    n = int(dur * SR)
    x = (sine(hz(m), n) + 0.25 * sine(hz(m) * 2, n) * np.exp(-np.arange(n) / SR / 0.25)) * exp_env(n, 0.012, dur / 4.2)
    return echo(x * vol * 0.8)


def glass(m: float, dur: float = 1.3, vol: float = 1.0) -> np.ndarray:
    n = int(dur * SR)
    x = sine(hz(m), n) * exp_env(n, 0.006, dur / 4.5) + 0.45 * sine(hz(m + 19), n) * exp_env(n, 0.004, dur / 7)
    return echo(x * vol * 0.7, tail=0.8)


def bass(m: float, dur: float = 1.2) -> np.ndarray:
    n = int(dur * SR)
    return (sine(hz(m), n) + 0.2 * sine(hz(m) * 2, n)) * exp_env(n, 0.01, dur / 3.2) * 0.9


def lowpass(x: np.ndarray, cutoff: float) -> np.ndarray:
    a = 1 - math.exp(-2 * math.pi * cutoff / SR)
    y = np.empty_like(x)
    acc = 0.0
    for i in range(len(x)):
        acc += a * (x[i] - acc)
        y[i] = acc
    return y


def pad(notes, dur: float = 3.4, vol: float = 1.0) -> np.ndarray:
    n = int((dur + 0.7) * SR)
    t = np.arange(n) / SR
    mix = np.zeros(n)
    for m in notes:
        for det in (-5, 5):
            f = hz(m) * 2 ** (det / 1200)
            # 三角波：奇次谐波按 1/n² 叠加
            w = sum(((-1) ** k) / ((2 * k + 1) ** 2) * np.sin(2 * math.pi * f * (2 * k + 1) * t) for k in range(4))
            mix += w
    env = np.minimum(1.0, t / 1.2) * np.minimum(1.0, np.maximum(0.0, (dur + 0.6 - t) / 1.4))
    return lowpass(mix * env, 1500) * vol * 0.05


def bandpass_noise(dur: float, f0: float, f1: float, q: float, seed: int = 1) -> np.ndarray:
    """噪声过一个中心频率按指数从 f0 扫到 f1 的带通滤波器。"""
    rng = np.random.default_rng(seed)
    n = int(dur * SR)
    noise = rng.uniform(-1, 1, n)
    out = np.zeros(n)
    x1 = x2 = y1 = y2 = 0.0
    b0 = b1 = b2 = a1 = a2 = 0.0
    for i in range(n):
        if i % 64 == 0:
            f = f0 * (f1 / f0) ** (i / n)
            w0 = 2 * math.pi * min(f, SR * 0.45) / SR
            alpha = math.sin(w0) / (2 * q)
            a0 = 1 + alpha
            b0, b1, b2 = alpha / a0, 0.0, -alpha / a0
            a1, a2 = -2 * math.cos(w0) / a0, (1 - alpha) / a0
        y = b0 * noise[i] + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2, x1 = x1, noise[i]
        y2, y1 = y1, y
        out[i] = y
    return out


def glide_tone(m0: float, m1: float, dur: float, saw: bool = False) -> np.ndarray:
    n = int(dur * SR)
    f = hz(m0) * (hz(m1) / hz(m0)) ** (np.arange(n) / n)
    phase = 2 * math.pi * np.cumsum(f) / SR
    return (2 * ((phase / (2 * math.pi)) % 1) - 1) if saw else np.sin(phase)


def riser() -> np.ndarray:
    dur = 2.6
    n = int(dur * SR)
    env = np.linspace(0, 1, n) ** 1.6 * np.minimum(1.0, np.maximum(0.0, (dur - np.arange(n) / SR) / 0.25))
    noise = bandpass_noise(dur, 300, 7000, 1.2, 3) * 4.0
    saw = lowpass(glide_tone(48, 84, dur, saw=True), 1800) * 0.25
    return echo((noise * 0.6 + saw) * env, tail=0.6)


def land_tick(m: float) -> np.ndarray:
    n = int(0.3 * SR)
    return echo(sine(hz(m), n) * exp_env(n, 0.003, 0.08) * 0.5, tail=0.5)


def finale() -> np.ndarray:
    n = int(5.7 * SR)
    out = np.zeros(n)
    kick = glide_tone(52, 34, 1.0) * exp_env(int(SR), 0.004, 0.35) * 1.1
    out[: len(kick)] += kick
    out += pad([48, 55, 64, 71, 74, 79], 5.0, 1.2)[:n]
    for k, m in enumerate([84, 88, 91, 95, 100]):
        tone = sine(hz(m), int(1.8 * SR)) * exp_env(int(1.8 * SR), 0.01, 0.5) * 0.18
        start = int((0.05 + k * 0.11) * SR)
        out[start : start + len(tone)] += tone[: n - start]
    sweep = bandpass_noise(1.2, 1500, 9000, 2, 7) * 3.0 * np.hanning(int(1.2 * SR))
    out[: len(sweep)] += sweep * 0.25
    return out


def rustle() -> np.ndarray:
    """手指划过的沙沙声：可循环，首尾做 0.1 秒交叉淡化。"""
    dur = 2.0
    x = bandpass_noise(dur + 0.1, 2400, 2400, 0.9, 11)
    x *= 3.0
    n = int(dur * SR)
    fade = int(0.1 * SR)
    head, tail = x[:fade], x[n : n + fade]
    ramp = np.linspace(0, 1, fade)
    body = x[:n].copy()
    body[:fade] = head * ramp + tail * (1 - ramp)
    return body * 0.5


def blip() -> np.ndarray:
    a = sine(hz(84), int(0.25 * SR)) * exp_env(int(0.25 * SR), 0.004, 0.08) * 0.4
    b = sine(hz(91), int(0.3 * SR)) * exp_env(int(0.3 * SR), 0.004, 0.09) * 0.4
    out = np.zeros(int(0.4 * SR))
    out[: len(a)] += a
    start = int(0.08 * SR)
    out[start : start + len(b)] += b
    return out


def write_ogg(name: str, signal: np.ndarray, peak: float = 0.8) -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    peak_now = float(np.max(np.abs(signal))) or 1.0
    pcm = np.int16(np.clip(signal / peak_now * peak, -1, 1) * 32767)
    with tempfile.TemporaryDirectory() as tmp:
        wav = pathlib.Path(tmp) / f"{name}.wav"
        with wave.open(str(wav), "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(SR)
            w.writeframes(pcm.tobytes())
        target = OUT / f"{name}.ogg"
        # 单声道源编成立体声：声像由播放时的左右音量决定，Vorbis 对两路相同的声道几乎不多占空间
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(wav), "-ac", "2", "-c:a", "vorbis",
                        "-strict", "-2", "-b:a", "64k", str(target)], check=True)
    print(f"{name}.ogg  {(OUT / (name + '.ogg')).stat().st_size // 1024} KB  {len(signal) / SR:.1f}s")


def main() -> int:
    for i, m in enumerate(NOTE_MIDI):
        write_ogg(f"note_{i}", pluck(m))
    for i, m in enumerate((48, 55)):
        write_ogg(f"bass_{i}", bass(m))
    for i, chord in enumerate(CHORDS):
        write_ogg(f"bed_{i}", pad(chord), 0.5)
    write_ogg("riser", riser(), 0.7)
    for i, m in enumerate((96, 100, 103)):
        write_ogg(f"tick_{i}", land_tick(m), 0.35)
    write_ogg("finale", finale(), 0.9)
    for i, m in enumerate(PING_MIDI):
        write_ogg(f"ping_{i}", glass(m), 0.8)
    write_ogg("rustle", rustle(), 0.6)
    write_ogg("blip", blip(), 0.6)
    total = sum(p.stat().st_size for p in OUT.glob("*.ogg"))
    print(f"共 {len(list(OUT.glob('*.ogg')))} 个，{total // 1024} KB")
    return 0


if __name__ == "__main__":
    sys.exit(main())
