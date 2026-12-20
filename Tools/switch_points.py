"""Find moments when a deck can take or give up the lead in a 4/4 mix.

Based on Zehren, Alunno and Bientinesi, "Automatic Detection of Cue Points
for DJ Mixing", https://arxiv.org/html/2007.08411v1 (sections 3 and 4).
Each candidate is the musical handoff. A fade-in can start bars earlier.

This implementation uses CPU NumPy with a supplied beat grid. To avoid
another model and a full CQT, it estimates drum activity from band attacks,
approximates HPSS by median filtering log-frequency power, and folds a
semitone filter bank into pitch classes. Four-bar checkerboard comparisons
use strong beats 1 and 3. Only the needed diagonals of the self-distance
matrix are computed. Bass is an extra feature for rhythm section swaps.

The paper targets EDM switch-ins. Here the four-bar phase vote is soft and
also measured locally to handle pickups and odd-length bridges. The DJ can
still exit into a sparse section, so candidates expose salience instead of
discarding every value below the paper's 0.40 entrance threshold. Scores
describe evidence within one recording. They do not measure compatibility
between two songs or the probability that a human will like a transition.
"""
import math

import numpy as np


def _median(values, axis, width):
    pad = [(0, 0), (0, 0)]
    pad[axis] = (width // 2, width // 2)
    frames = np.lib.stride_tricks.sliding_window_view(
        np.pad(values, pad, mode="edge"), width, axis=axis)
    return np.median(frames, axis=-1)


def _spectrum(audio, sr):
    """Bound the working FFT buffer even for long club edits."""
    n = 2 ** round(math.log2(sr * 0.093))
    hop = round(sr * 0.022)
    window = np.hanning(n).astype(np.float32)
    frames = np.lib.stride_tricks.sliding_window_view(audio, n)[::hop]
    times = (np.arange(len(frames)) * hop + n / 2) / sr
    freq = np.fft.rfftfreq(n, 1 / sr)
    # Combine neighboring FFT bins for energy-preserving log bands. Low
    # pitches unresolved by this window are omitted from the chromagram.
    lo = np.searchsorted(freq, 29.0)
    midi = np.rint(12 * np.log2(freq[lo:] / 32.7032)).astype(int).clip(0)
    edges = np.r_[0, 1 + np.flatnonzero(np.diff(midi))]
    notes = midi[edges]
    widths = np.diff(np.r_[edges, len(midi)]).astype(np.float32)
    power = np.empty((len(times), len(edges)), np.float32)
    for begin in range(0, len(times), 384):
        spectrum = np.fft.rfft(frames[begin:begin+384] * window, axis=1)
        magnitude = np.abs(spectrum[:, lo:])
        np.square(magnitude, out=magnitude)
        power[begin:begin+384] = np.add.reduceat(magnitude, edges, axis=1)
    return times, power, notes, widths


def _features(audio, sr, times):
    centers, power, notes, widths = _spectrum(audio, sr)
    edges = np.searchsorted(centers, times)
    counts = np.diff(edges)
    length = len(counts)

    def mean(values):
        result = np.add.reduceat(values[:edges[-1]], edges[:-1], axis=0)
        return result / (counts[:, None] if values.ndim == 2 else counts)

    # Estimate a soft harmonic mask on energy density. Normalize bin widths
    # before comparing frequencies so wider treble bands don't win by size.
    density = power / widths
    horizontal = _median(density, 0, 9)
    vertical = _median(density, 1, 11)
    mask = horizontal / (horizontal + vertical + 1e-16)
    sustained = np.minimum(power, 1.8 * horizontal * widths) * mask**2
    harmonic = mean(sustained)
    bands = mean(power)
    tonal = np.sqrt(harmonic.sum(axis=1))
    drums = np.sqrt(np.maximum(0, (bands - harmonic).sum(axis=1)))
    bass = np.sqrt(bands[:, notes < 25].sum(axis=1))
    spectrum = np.sqrt(bands[:, notes < 84])
    chroma = np.zeros((length, 12))
    for i in np.flatnonzero((notes >= 24) & (notes < 84)):
        chroma[:, notes[i] % 12] += harmonic[:, i]
    chroma = np.sqrt(chroma)
    norm = np.linalg.norm(chroma, axis=1, keepdims=True)
    chroma /= np.maximum(norm, norm.max() * 0.08 + 1e-12)

    # A transient just ahead of the downbeat belongs with the following
    # groove. Quantize its attack to the closest eighth for pattern changes.
    eighths = 4 * (centers - times[0]) / (times[1] - times[0])
    freq = 32.7032 * 2 ** (notes / 12)
    pulse, reliable = [], []
    for low, high in ((30, 145), (150, 2400), (4400, 10500)):
        energy = np.sqrt(power[:, (freq >= low) & (freq < high)].sum(axis=1))
        rise = energy[2:] - energy[:-2]
        # A relative floor prevents tiny flutter in quiet passages from
        # becoming a spurious run of hat or kick events.
        floor = max(float(np.percentile(energy, 95)) * 0.16,
                    float(np.median(np.abs(rise))) * 3, float(tonal.max()) * 0.008, 1e-10)
        attack = np.flatnonzero((rise[1:-1] > rise[:-2]) &
                                (rise[1:-1] >= rise[2:]) & (rise[1:-1] > floor)) + 1
        when = eighths[attack + 1]
        slots = np.rint(when).astype(int)
        slots = slots[(slots >= 0) & (slots < 4 * length)]
        hits = np.bincount(slots, minlength=4 * length).reshape(length, 4)
        pulse.append(np.column_stack((hits.sum(axis=1), hits)))
        # Broadband noise also causes band attacks, but doesn't lock to
        # eighths or sixteenths. Leave room for swing and unquantized drums.
        lock = max(abs(np.exp(1j * f * np.pi * when).mean()) for f in (2, 4)) if len(when) else 0
        reliable.append(0.28 + 0.72 * np.clip((lock - 0.09) / 0.32, 0, 1))

    return [*pulse, tonal, drums, spectrum, chroma, bass], tonal, drums, bass, chroma, reliable


def _checkerboard(values):
    """Standardized Euclidean novelty across eight strong beats on each side."""
    x = values.reshape(len(values), -1).astype(float)
    # Limit the effect of rare spikes, numerical jitter and near-empty
    # frequency bands. A single loud hit must not set the song's structure.
    ref = np.sqrt(np.mean(x**2, axis=0))
    scale = np.maximum(x.std(axis=0), 0.12 * ref + 0.025 * ref.max() + 1e-10)
    z = np.clip((x - np.median(x, axis=0)) / scale, -3.2, 3.2)
    # Compare full four-bar regions. Near an edge, shorten both sides
    # symmetrically instead of inventing a change by zero-padding silence.
    curve = np.zeros(len(x))
    for half in (4, 8):
        if len(x) < 2 * half:
            continue
        weights = np.exp(-0.5 * ((np.arange(half) + 0.5) / (0.76 * half))**2)
        weights /= weights.sum()
        signs = np.r_[weights[::-1], -weights]
        off_diagonal = 1 - np.sum(weights**2)
        section = np.zeros(len(x) - 2 * half + 1)
        for lag in range(1, 2 * half):
            delta = z[lag:] - z[:-lag]
            diagonal = np.sqrt(np.mean(delta**2, axis=1))
            pairs = signs[:-lag] * signs[lag:]
            # Exclude zero self-distances from the within-region mean.
            # Otherwise unchanging random textures score above zero by size.
            pairs[pairs > 0] /= off_diagonal
            section -= np.correlate(diagonal, pairs, "valid")
        # Repeated evidence over four bars takes precedence. The small
        # window sharpens the exact downbeat and rescues short intros.
        where = slice(half, len(x) - half + 1)
        if half == 4:
            curve[where] = 0.65 * section
        else:
            curve[where] = 0.8 * section + 0.2 * curve[where]
    curve = np.maximum(curve, 0)
    return curve / max(curve.max(), 0.65)


def _phase(novelty, peaks, bars, bar, downbeats):
    """RMS vote over eight offsets plus nearby independent phrase evidence."""
    mass = novelty**2
    phase = np.sqrt([np.mean(mass[i::8]) for i in range(8)])
    baseline = np.min(phase)
    phase = (phase - baseline) / max(phase.max() - baseline, 0.05)
    # Weak or contradictory global phases deserve less confidence.
    certainty = np.clip(2 * (phase.max() - np.median(phase)), 0, 1)
    phase = 0.50 + certainty * (phase - 0.50)
    votes = peaks * mass
    indices = np.arange(len(bars)) * 2
    support = np.zeros(len(bars))
    total = np.zeros(len(bars))
    # Discount the candidate's own peak and fall back to the global phase
    # if there are no surrounding phrases. Reach sixteen bars each way.
    for distance in range(-32, 33, 2):
        if abs(distance) < 4:
            continue
        near = indices + distance
        keep = (near >= 0) & (near < len(votes))
        amount = votes[near[keep]] * (1 - abs(distance) / 48)
        total[keep] += amount
        if distance % 8 == 0:
            support[keep] += amount
    broad = phase[indices % 8]
    local = (support + 0.26 * broad) / (total + 0.26)
    score = 0.40 * broad + 0.60 * local
    if downbeats is not None:
        known = np.asarray(downbeats, dtype=float).ravel()
        known = np.sort(known[np.isfinite(known)])
        if len(known):
            pairs = np.searchsorted(known, bars)
            left = np.abs(known[np.maximum(0, pairs - 1)] - bars)
            right = np.abs(known[np.minimum(len(known) - 1, pairs)] - bars)
            error = np.minimum(left, right) / min(0.095, 0.045 * bar)
            agree = np.exp(-0.5 * np.minimum(error, 10)**2)
            # Trust a corroborated grid. One missing neural downbeat should
            # never move the switch off the DJ's sample-accurate bar grid.
            nearby = np.convolve(np.pad(agree, 1, mode="edge"), [0.25, 0.5, 0.25], "valid")
            score *= 0.70 + 0.30 * nearby
    return np.clip(score, 0, 1)


def _repetition(context, i):
    """A repeated A B A B chord loop can mimic four different sections."""
    penalty = 0.0
    for start in (i-8, i-16, i-24):
        if start < 0 or start + 32 > len(context):
            continue
        a, b, c, d = context[start:start+32].reshape(4, 8, -1).mean(axis=1)
        distance = np.linalg.norm(a-b) + np.linalg.norm(c-d)
        repeated = np.linalg.norm(a-c) + np.linalg.norm(b-d)
        if distance > 0.15:
            penalty = max(penalty, 1 - repeated / (0.85 * distance))
    return penalty


def switch_points(mono, sr, bpm, grid, downbeats):
    """Return chronological handoffs on grid + n * 240 / bpm, in seconds.

    mono is a one-dimensional floating point mix (normally 22050 Hz).
    downbeats contains optional measured bar times. All scores are 0..1
    except rise, the signed change in energy and rhythm (-1..1). bass and
    salience describe the following four bars relative to this recording.
    """
    sr, bpm, grid = float(sr), float(bpm), float(grid)
    if not (8000 <= sr <= 96000 and 25 <= bpm <= 350 and math.isfinite(grid)):
        return []
    audio = np.asarray(mono, dtype=np.float32)
    if audio.ndim != 1 or not audio.size or not np.isfinite(audio).all():
        return []
    bar = 240 / bpm
    first = grid % bar
    if first > bar - 1e-8:
        first = 0.0
    count = math.floor(((len(audio) + 0.5) / sr - first) * 2 / bar + 1e-10)
    if count < 8 or np.max(np.abs(audio)) < 1e-7:
        return []
    times = first + np.arange(count + 1) * bar * 0.5
    bars = times[:-1:2]
    features, harmonic, drums, bass, chroma, reliable = _features(audio, sr, times)
    curves = np.stack([_checkerboard(feature) for feature in features], axis=1)
    curves[:, :3] *= reliable
    strongest = np.sort(curves, axis=1)
    novelty = (0.55 * strongest[:, -1] + 0.28 * strongest[:, -3:].mean(axis=1)
               + 0.17 * strongest.mean(axis=1))
    window = np.lib.stride_tricks.sliding_window_view(np.pad(curves, ((4, 4), (0, 0))), 9, axis=0)
    peaks = np.any((curves >= 0.30) & (curves >= window.max(axis=2) - 1e-7), axis=1)
    period = _phase(novelty, peaks, bars, bar, downbeats)
    # Use a soft bass floor when a song has almost no activity below 130 Hz.
    overall = np.hypot(harmonic, drums)
    reference = max(float(overall.max()), 1e-10)
    salience = harmonic / max(float(harmonic.max()), reference * 0.02)
    low = bass / max(float(bass.max()), reference * 0.18)
    # Tonal leakage in the percussive estimate can vary with pitch. Keep
    # that residual small for unaccompanied vocals and sustained chords.
    percussion = drums / max(float(drums.max()), reference * 0.50)
    drive = 0.38 * overall / reference + 0.40 * low + 0.22 * percussion
    context = np.column_stack((chroma, salience, low, percussion))

    candidates = []
    for j, at in enumerate(bars):
        i = 2 * j
        if i < 4 or i + 4 > count:
            continue
        # Allow an early pickup close to an otherwise strong downbeat.
        near = slice(i-1, i+2)
        if not peaks[i] and not np.any(peaks[near] & (novelty[near] <= 1.25 * novelty[i])):
            continue
        before, after = slice(max(0, i-8), i), slice(i, i+8)
        pre, post = drive[before].mean(), drive[after].mean()
        rise = np.clip((post - pre) / max(pre, post, 0.25), -1, 1)
        # Recurrent chord movement alone has less structural significance.
        # Keep genuine repeated breakdowns and drops at their full strength.
        loop = _repetition(context, i) * np.clip((0.22 - abs(rise)) / 0.14, 0, 1)
        strength = novelty[i] * (1 - 0.90 * loop)
        if strength < 0.28 or (period[j] < 0.26 and strength < 0.60):
            continue
        quality = strength * (0.65 + 0.35 * period[j]) + 0.06 * abs(rise)
        point = dict(at=float(at), novelty=float(strength),
                     salience=float(salience[after].mean()), period=float(period[j]),
                     rise=float(rise), bass=float(low[after].mean()))
        candidates.append((quality, i, point))
    # Nearby peaks in different features can describe the same boundary.
    selected = {}
    for _, i, point in sorted(candidates, reverse=True):
        if i-2 not in selected and i+2 not in selected:
            selected[i] = point
    return [selected[i] for i in sorted(selected)]
