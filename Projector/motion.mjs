// IDs and musical landmarks mirror Native/Remix.swift. These gestures run
// inside the 3D space. They change a fixture, camera, emitter or shutter
// rather than replaying a canned transition over the canvas.
const flat = Object.freeze({ lift: 0, swipe: 0, focus: 0, spin: 0 })
const tau = Math.PI * 2
const bound = n => Math.max(-1, Math.min(n, 1))

// Timing for an unprepared preview. A printed Pitch Play supplies the
// actual pad strikes, including held notes and rests, from the audio edit.
const call = [[4, 2, 0.74], [5.5, 5, 0.66], [6, 2, 0.79]]
const reply = [[8, 2, 0.83], [8.75, 2, 0.57], [9.5, 5, 0.79], [10, 4, 0.85], [11.5, 6, 0.65]]
const cadence = at => [2, 4, 5, 4, 7, 5, 4, 2].map((pad, i) => [at + i / 2, pad, i % 2 ? 0.83 : 0.94])
const preview = { 8: cadence(4), 16: [...call, ...reply, ...cadence(12)] }

export function motion(id, p, bands, beats = 16, taps) {
  if (!Number.isInteger(id) || id < 0 || id > 36 || !(p > 0 && p < 1)) return flat
  const arc = Math.sin(Math.PI * p)
  const ramp = p - 0.5
  const wave = (cycles, bias = 0) => Math.sin((p * cycles + bias) * tau)
  const mark = (at, width) => Math.exp(-(((p - at) / width) ** 2))
  const echo = (count, fade, offset) => Math.cos(tau * count * (p - offset)) * Math.exp(-p * fade)
  const turn = at => Math.tanh((p - at) * 21)
  const { low, mid, high, hit } = bands
  const bass = (0.3 + low * 0.7) * mark(0.5, 0.093)
  const punch = 0.39 + 0.61 * hit
  const pose = (lift, swipe, focus, spin = 0) => ({
    lift: arc * bound(lift), swipe: arc * bound(swipe),
    focus: arc * bound(focus), spin: arc * bound(spin)
  })
  switch (id) {
    case 0: return pose(0.45, ramp, arc * 0.18)
    case 1: return pose(0.63, echo(3, 1.7, 0.13), echo(3, 1.1, 0.04))
    case 2: return pose(0.11, turn(0.26) * 0.37, mark(0.26, 0.17))
    case 3: return pose(0.52 + bass, 0.74 * turn(0.5), bass, 0.25 * wave(1))
    case 4: return pose(0.46, Math.tanh(wave(2) * 3), punch * mid, 0.26 * wave(2))
    case 5: return pose(0.81, 0.51 * wave(1 + 4 * p), mark(0.84, 0.11), p)
    case 6: return pose(0.31 + mark(0.26, 0.089), -turn(0.54), mark(0.91, 0.08) - mark(0.64, 0.19))
    case 7: return pose(0.62, 0.41 * wave(0.78), -p, 1 - p * p)
    case 8: return pose(0.48, -0.41 * turn(0.51), -wave(1), -p)
    case 9: return pose(0.35 + mid * 0.51, turn(0.76), mid * mark(0.75, 0.14))
    case 10: return pose(0.62, wave(1.5), high * mark(0.21, 0.15) + bass + mid * mark(0.81, 0.15))
    case 11: return pose(0.66, echo(4, 1.13, 0.17), 0.46 * high, echo(2, 0.86, 0))
    case 12: return pose(punch, 0.58 * wave(4), 0.19 + bass)
    case 13: return pose(0.54, wave(1.44), mark(0.27, 0.17) - mark(0.49, 0.21) + mark(0.83, 0.16))
    case 14: return pose(0.46, turn(0.45) * 0.5, mid * wave(1, 0.21), 0.22 * turn(0.63))
    case 15: return pose(0.9, 0.22 * wave(1), -arc, 0.8 * wave(0.73))
    case 16: return pose(0.61 + low * 0.31, 0.54 * wave(2 + p), bass, wave(0.8))
    case 17: return pose(0.51, 0.24 * high * wave(6), high * mark(0.24, 0.27) + bass)
    case 18: return pose(0.52, echo(2, 1.67, 0.12), mark(0.82, 0.13) - 0.4 * arc)
    case 19: return pose(0.63, wave(3 + 2 * p) * 0.37, punch * 0.55, turn(0.53) * 0.61)
    case 20: return pose(0.81, 0.57 * turn(0.48), bass + mid * mark(0.78, 0.08), wave(0.68))
    case 21: return pose(0.39, Math.tanh(wave(p < 0.5 ? 2 : 4) * 2.2), 0.45 * punch, -ramp)
    case 22: return pose(0.67, 0.36 * wave(0.75), turn(0.49) * (0.51 + high * 0.39))
    case 23: return pose(0.52, 0.39 * wave(1), 0.45 * bass + mid * mark(0.76, 0.19), ramp * 0.61)
    case 24: return pose(0.72, 0.31 * echo(3, 0.82, 0.47), -ramp, -turn(0.53))
    case 25: return pose(0.85, wave(1 + p * 2) * 0.5, punch * p, p * p)
    case 26: return pose(0.58, echo(3, 0.77, 0.04), echo(1.5, 1.21, 0.14), 0.22)
    case 27: return pose(0.6, 0.58 * wave(p < 0.5 ? 2 : 4), punch * 0.68, wave(3) * 0.32)
    case 28: return pose(0.7, turn(0.23) * 0.48, mid * 0.68 + 0.12 * wave(1))
    case 29: return pose(0.58, mark(0.35, 0.14) - mark(0.66, 0.09), mid * (mark(0.34, 0.14) + mark(0.69, 0.09)))
    case 30: return pose(mid * 0.7, echo(3, 1.22, 0.39), mid * mark(0.28, 0.18), -0.23 * wave(2))
    case 31: return pose(0.68, 0.63 * turn(0.41), mid * mark(0.19, 0.13) + bass)
    case 32: return pose(0.58, 0.38 * wave(2), punch * 0.49 + bass, 0.35 * turn(0.35))
    case 33: return pose(0.42 + 0.43 * mid, 0.45 * wave(0.9), mid * (mark(0.31, 0.14) + mark(0.65, 0.13)))
    case 34: return pose(0.49, low * mark(0.38, 0.09) - 0.37 * turn(0.54), bass, ramp)
    case 35: return pose(0.62, wave(2 + p * 2) * 0.61, punch * 0.62, wave(2) * 0.28)
    case 36: {
      const length = beats === 8 ? 8 : 16
      const strikes = Array.isArray(taps) && taps.length ? taps : preview[length]
      const moment = p * length
      let key = 0, energy = 0
      for (let i = 0; i < Math.min(strikes.length, 24); i++) {
        const tap = strikes[i]
        if (!Array.isArray(tap) || tap.length < 3) continue
        const [at, pad, velocity] = tap
        if (!Number.isFinite(at) || !Number.isFinite(pad) || !Number.isFinite(velocity)) continue
        const distance = moment - at
        if (distance < -0.61 || distance > 1.09) continue
        const gate = distance < 0 ? 0.18 : 0.33
        const pulse = Math.exp(-((distance / gate) ** 2)) * bound(velocity)
        key += pulse * bound((pad - 3.5) / 3.5)
        energy += pulse
      }
      const hand = Math.sin((moment - 4) * tau / 8)
      // The fixtures can answer individual notes. Ease the camera over
      // the whole bar so a quick trill never whips the view around.
      return pose(0.27 + key * 0.22 + energy * 0.19, hand * 0.39 + key * 0.38,
        0.17 + energy * (0.34 + mid * 0.21), hand * 0.14 + key * 0.034)
    }
  }
}
