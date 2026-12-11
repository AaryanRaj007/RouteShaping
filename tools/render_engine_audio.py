"""Render the truck's sound loops and one-shots into godot/assets/audio/generated/.

    python/.venv/bin/python tools/render_engine_audio.py

Needs only numpy. Every loop is built to repeat exactly: events are placed circularly
and all filtering is done on the FFT of the whole loop, so there is no seam.
Prints a verification table and exits 1 if an engine loop breaks a limit.
"""
import json
import sys
import wave
from pathlib import Path

import numpy as np

SR = 22050
OUT = Path(__file__).resolve().parent.parent / "godot/assets/audio/generated"
RPMS = [800, 1100, 1500, 2000, 2500, 3500, 4500]  # neighbours at most 1.4x apart

# ---- Engine character. Change, re-run, re-check the table. -----------------------
# Big-block cross-plane V8, firing order 1-8-4-3-6-5-7-2: which exhaust bank each of
# the 8 firings goes to (L R R L R L L R). The uneven spacing per bank is the burble.
BANKS = [0, 1, 1, 0, 1, 0, 0, 1]
CYL_AMP = [1.0, 0.55, 0.88, 0.45, 0.97, 0.70, 0.52, 0.82]  # per cylinder: the idle lope
LUMP_FADE_RPM = (800, 3500)  # lope is full at the first, mostly gone at the second
LUMP_LEFT_AT_HIGH = 0.15
BANK_SPLIT = (0.8, 0.1)           # how separate the two exhausts are, idle -> high revs
                                  # (1 = two pipes, 0 = fully merged by a crossover)
TIMING_JITTER = (0.035, 0.010)  # fraction of the firing interval, idle -> redline
AMP_JITTER = (0.12, 0.06)
PULSE_DECAY_S = (0.0014, 0.0120)  # combustion pulse decay limits
ROUGHNESS = 0.55                  # noise multiplied onto each pulse (exhaust turbulence)
PIPE_DELAY_S = (0.0079, 0.0091)   # left and right exhaust pipe (comb filter)
PIPE_FEEDBACK = 0.50
MUFFLER = [(68, 2.5, 2.2), (112, 4.0, 2.0), (185, 4.0, 1.5), (310, 2.5, 1.6)]  # Hz, Q, gain
DRIVE = 2.2                       # distortion: harmonics and grit
LOWPASS_HZ = {"on": 900.0, "off": 420.0}   # throttle opens the filter
INTAKE_NOISE = {"on": 0.16, "off": 0.05}   # broadband intake and mechanical noise
INTAKE_BAND = (180.0, 1300.0)
RUMBLE = 0.30                     # sub-bass layer
# ---- Limits the table is checked against ------------------------------------------
CENTROID_MAX = {"on": 450.0, "off": 320.0}
BELOW_500_MIN = 0.70


def noise(rng, n):
    return rng.uniform(-1.0, 1.0, n)


def filt(x, response):
    """Circular filtering: response(f) is the complex transfer function."""
    f = np.fft.rfftfreq(len(x), 1.0 / SR)
    return np.fft.irfft(np.fft.rfft(x) * response(f), len(x))


def lowpass(x, fc, order=2):
    return filt(x, lambda f: (1.0 + 1j * f / fc) ** -order)


def highpass(x, fc, order=2):
    return filt(x, lambda f: ((1j * f / fc) / (1.0 + 1j * f / fc)) ** order)


def resonator(f, f0, q):
    """Second-order band-pass, peak gain 1."""
    x = 1j * f / (f0 * q)
    return x / (1.0 - (f / f0) ** 2 + x)


def add_circular(out, start, shape):
    idx = (int(round(start)) + np.arange(len(shape))) % len(out)
    np.add.at(out, idx, shape)


def pulse(decay_s):
    """Pressure pulse: 0.6 ms rise, exponential fall."""
    t = np.arange(int(SR * decay_s * 6)) / SR
    return np.minimum(t / 0.0006, 1.0) * np.exp(-t / decay_s)


def normalise(x, rms, peak=0.89):
    x = x * rms / np.sqrt(np.mean(x ** 2))
    return x * min(1.0, peak / np.max(np.abs(x)))


def engine_loop(rpm, mode, seed):
    rng = np.random.default_rng(seed)
    cycle_s = 120.0 / rpm  # one four-stroke cycle = 2 revolutions = 8 firings
    cycles = max(10, round(2.4 / cycle_s))
    n = int(round(cycles * cycle_s * SR))
    real_rpm = cycles * 120.0 * SR / n
    interval = n / (cycles * 8)  # samples between firings
    rev = (rpm - 800) / 3700.0
    off = mode == "off"

    lump = np.interp(rpm, LUMP_FADE_RPM, (1.0, LUMP_LEFT_AT_HIGH))
    amps = 0.75 + (np.array(CYL_AMP) - 0.75) * lump * (1.25 if off else 1.0)
    jitter_t = np.interp(rev, (0, 1), TIMING_JITTER) * (1.8 if off else 1.0)
    jitter_a = np.interp(rev, (0, 1), AMP_JITTER) * (2.0 if off else 1.0)
    decay = np.clip(0.30 * interval / SR, *PULSE_DECAY_S) * (1.6 if off else 1.0)

    banks = [np.zeros(n), np.zeros(n)]
    base = pulse(decay)
    for c in range(cycles):
        for k in range(8):
            start = (c * 8 + k + rng.normal(0, jitter_t)) * interval
            amp = amps[k] * max(0.2, 1.0 + rng.normal(0, jitter_a))
            if off and rng.random() < 0.05:  # unburnt fuel going off in the pipe
                amp *= 1.9
            add_circular(banks[BANKS[k]], start, amp * base * (1.0 + ROUGHNESS * noise(rng, len(base))))

    split = np.interp(rpm, LUMP_FADE_RPM, BANK_SPLIT)
    mixed = [0.5 * ((1 + split) * banks[b] + (1 - split) * banks[1 - b]) for b in (0, 1)]
    exhaust = np.zeros(n)
    for bank, delay in zip(mixed, PIPE_DELAY_S):
        exhaust += filt(bank, lambda f: 1.0 / (1.0 - PIPE_FEEDBACK * np.exp(-2j * np.pi * f * delay)))
    exhaust = filt(exhaust, lambda f: 0.35 + sum(g * resonator(f, f0, q) for f0, q, g in MUFFLER))
    exhaust = np.tanh(DRIVE * exhaust / np.percentile(np.abs(exhaust), 95))
    exhaust = lowpass(exhaust, LOWPASS_HZ[mode] * (1.0 + 0.25 * rev))

    # Intake and valvetrain noise breathes with the firing pulses.
    env = lowpass(banks[0] + banks[1], 120.0, 1)
    env /= env.max()
    intake = highpass(lowpass(noise(rng, n), INTAKE_BAND[1]), INTAKE_BAND[0]) * (0.4 + env)
    intake *= INTAKE_NOISE[mode] * (0.7 + 0.6 * rev) * exhaust.std() / intake.std()

    # Sub-bass: the firing envelope itself, plus a half-firing-rate throb.
    low = lowpass(banks[0] + banks[1], 90.0, 3)
    low -= low.mean()
    sub = low / low.std() + 0.5 * np.sin(2 * np.pi * 4 * cycles * np.arange(n) / n)
    sub *= RUMBLE * exhaust.std() / sub.std()

    x = highpass(exhaust + intake + sub, 30.0)
    return normalise(x, 0.20), real_rpm


def measure(x, rpm):
    expected = rpm / 15.0
    spec = np.abs(np.fft.rfft(x)) ** 2
    f = np.fft.rfftfreq(len(x), 1.0 / SR)
    centroid = float((f * spec).sum() / spec.sum())
    below = float(spec[f < 500].sum() / spec.sum())
    audible = float(spec[(f >= 80) & (f < 500)].sum() / spec.sum())  # small speakers
    # Firing tone: the strongest spectral line between 0.6x and 1.6x the expected rate,
    # and its level against the loudest line of the whole loop (0 dB = it is the loudest).
    near = (f > 0.6 * expected) & (f < 1.6 * expected)
    fundamental = float(f[near][np.argmax(spec[near])])
    level = float(10 * np.log10(spec[near].max() / spec.max()))
    # Loudness modulation at the firing rate (the "chug"; only meaningful at low rpm).
    env = lowpass(np.abs(x), 700.0)
    amp = 2.0 * np.abs(np.fft.rfft(env - env.mean())) / len(x)
    depth_firing = float(amp[np.argmin(np.abs(f - expected))] / env.mean())
    # Lope: loudness of each of the 8 firings, averaged over all engine cycles.
    cycles = int(round(len(x) / SR * rpm / 120.0))
    slots = np.linspace(0, len(x), cycles * 8 + 1).astype(int)
    rms = np.array([np.sqrt(np.mean(x[a:b] ** 2)) for a, b in zip(slots[:-1], slots[1:])])
    per_cyl = rms.reshape(cycles, 8).mean(axis=0)
    lope = float((per_cyl.max() - per_cyl.min()) / per_cyl.max())
    seam = float(abs(x[0] - x[-1]) / np.percentile(np.abs(np.diff(x)), 99.9))
    return dict(expected=expected, fundamental=fundamental, centroid=centroid, below=below, audible=audible,
                level=level, seam=seam, depth=depth_firing, lope=lope)


# ---- Effects ----------------------------------------------------------------------
def band_noise(rng, n, lo, hi):
    return highpass(lowpass(noise(rng, n), hi), lo, 1)


def effects():
    rng = np.random.default_rng(7)
    out = {}
    n = SR * 2
    slow = lambda fc: lowpass(noise(rng, n), fc)
    # Tire noise, one loop per surface: low, grainy, each with its own texture.
    grains = lambda rate, lo, hi: band_noise(rng, n, lo, hi) * np.maximum(0, slow(rate) / slow(rate).std() - 0.3)
    out["tire_dirt"] = band_noise(rng, n, 50, 380) + 0.6 * grains(25, 150, 900)
    out["tire_grass"] = band_noise(rng, n, 40, 220) + 0.3 * grains(12, 200, 700)
    out["tire_rock"] = 0.7 * band_noise(rng, n, 60, 600) + 1.4 * grains(45, 250, 1600)
    squelch = slow(7)
    out["tire_mud"] = band_noise(rng, n, 35, 200) * (1.0 + 1.5 * np.abs(squelch) / squelch.std())
    out["wind"] = band_noise(rng, SR * 3, 40, 260) * (1.0 + 0.25 * lowpass(noise(rng, SR * 3), 2) / 0.01)
    for k in out:
        out[k] = normalise(out[k], 0.16)

    def one_shot(seconds, shape):
        t = np.arange(int(SR * seconds)) / SR
        x = shape(t) * np.minimum(t / 0.002, 1.0) * np.minimum((seconds - t) / 0.02, 1.0)
        return x * 0.89 / np.max(np.abs(x))

    def soft(t, hi, lo=30.0):
        return band_noise(rng, len(t), lo, hi)

    out["thud"] = one_shot(0.7, lambda t: np.sin(2 * np.pi * (34 + 25 * np.exp(-t / 0.05)) * t) * np.exp(-t / 0.18)
                           + 0.8 * soft(t, 130) / soft(t, 130).std() * 0.4 * np.exp(-t / 0.07))
    for i, base in enumerate((1.0, 1.13)):  # suspension clunk: struck steel, damped
        out[f"clunk_{i + 1}"] = one_shot(0.4, lambda t: sum(
            g * np.sin(2 * np.pi * f * base * t) * np.exp(-t / d)
            for f, g, d in ((74, 1.0, 0.10), (131, 0.7, 0.07), (233, 0.45, 0.05), (410, 0.2, 0.025)))
            + 0.5 * soft(t, 900, 150) * np.exp(-t / 0.008))
    for i in range(4):  # exhaust pops
        d = 0.012 + 0.006 * i
        out[f"pop_{i + 1}"] = one_shot(0.22, lambda t: np.tanh(3 * (
            band_noise(rng, len(t), 70, 650) * 3 * np.exp(-t / d)
            + np.sin(2 * np.pi * (95 + 12 * i) * t) * np.exp(-t / (d * 2.5)))))
    return out


def save(name, x):
    with wave.open(str(OUT / f"{name}.wav"), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes((np.clip(x, -1, 1) * 32000).astype("<i2").tobytes())


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    failures = []
    manifest = {"loops": []}
    print(f"{'loop':<14}{'firing Hz':>10}{'measured':>10}{'dB':>6}{'centroid':>10}{'<500 Hz':>9}{'80-500':>8}"
          f"{'seam':>7}{'firing AM':>11}{'lope':>7}")
    for mode in ("on", "off"):
        for i, rpm in enumerate(RPMS):
            x, real_rpm = engine_loop(rpm, mode, 100 + i + (50 if mode == "off" else 0))
            name = f"engine_{mode}_{rpm}"
            save(name, x)
            manifest["loops"].append({"file": name + ".wav", "mode": mode, "rpm": real_rpm, "samples": len(x)})
            m = measure(x, real_rpm)
            bad = []
            if m["centroid"] > CENTROID_MAX[mode]:
                bad.append(f"centroid {m['centroid']:.0f} > {CENTROID_MAX[mode]:.0f} Hz")
            if m["below"] < BELOW_500_MIN:
                bad.append(f"only {m['below']:.0%} below 500 Hz")
            if abs(m["fundamental"] / m["expected"] - 1) > 0.03:
                bad.append(f"firing line {m['fundamental']:.1f} Hz, expected {m['expected']:.1f}")
            if m["seam"] > 1.0:
                bad.append(f"seam step {m['seam']:.2f}x the signal's largest steps")
            if rpm == 800 and m["lope"] < 0.15:
                bad.append(f"idle lope only {m['lope']:.0%}")
            failures += [f"{name}: {b}" for b in bad]
            print(f"{mode + ' ' + str(rpm):<14}{m['expected']:>10.1f}{m['fundamental']:>10.1f}{m['level']:>6.0f}{m['centroid']:>10.0f}"
                  f"{m['below']:>9.0%}{m['audible']:>8.0%}{m['seam']:>7.2f}{m['depth']:>11.2f}{m['lope']:>7.0%}"
                  f"{'  FAIL' if bad else ''}")
    for name, x in effects().items():
        save(name, x)
    (OUT / "manifest.json").write_text(json.dumps(manifest, indent=1))
    size = sum(p.stat().st_size for p in OUT.glob("*.wav"))
    print(f"\n{len(list(OUT.glob('*.wav')))} files, {size / 1e6:.1f} MB in {OUT}")
    print(f"limits: centroid on <= {CENTROID_MAX['on']:.0f}, off <= {CENTROID_MAX['off']:.0f} Hz; "
          f">= {BELOW_500_MIN:.0%} below 500 Hz; firing line within 3%; seam <= 1.0; idle lope >= 15%")
    if failures:
        print("\n!!! SOUND CHECK FAILED !!!\n  " + "\n  ".join(failures))
        sys.exit(1)
    print("RESULT: PASS")


if __name__ == "__main__":
    main()
