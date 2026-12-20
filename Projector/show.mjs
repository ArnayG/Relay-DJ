import * as T from 'three/webgpu'
import { drive, optics } from './studio.mjs'
import { motion } from './motion.mjs'
import { parallax } from './parallax.mjs'
import { undercurrent } from './undercurrent.mjs'
import { furnace } from './furnace.mjs'
import { sideways } from './sideways.mjs'
import { iris, vault } from './lasers.mjs'

const factories = new Map([[29, parallax], [30, undercurrent], [31, furnace], [40, iris], [41, vault], [43, sideways]])
const scenes = new Map()
const camera = new T.PerspectiveCamera(54, 16 / 9, 0.06, 105)
const post = message => window.webkit?.messageHandlers?.relay?.postMessage(message)
const clamp = (n, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, Number.isFinite(n) ? n : lo))
let renderer, paint, previous, pending, timer
let ready = false, failed = false, busy = false, due = 0, previousTime = -Infinity
let width = 0, height = 0

function fail(error) {
  if (failed) return
  failed = true
  pending = undefined
  if (timer) clearTimeout(timer)
  post('fail:' + String(error?.message || error || 'projector unavailable').replace(/\s+/g, ' ').slice(0, 122))
}

function frame(raw) {
  const scene = raw.scene
  const reduced = !!raw.reduced
  const pressure = !!raw.pressure
  const aspect = clamp(raw.aspect || 16 / 9, 0.15, 8)
  const move = Number.isInteger(raw.move) ? raw.move : -1
  const phase = reduced || move < 0 ? 0 : clamp(raw.progress)
  const fields = reduced
    ? { seconds: 6.32, beat: 12.64, hit: 0, low: 0.51, mid: 0.41, high: 0.39, cross: 0.5 }
    : { seconds: clamp(raw.seconds, 0, 1e6), beat: clamp(raw.beat, 0, 1e6), hit: clamp(raw.hit),
        low: clamp(raw.low), mid: clamp(raw.mid), high: clamp(raw.high), cross: clamp(raw.cross) }
  const take = clamp(raw.take), grade = Number.isInteger(raw.grade) ? raw.grade : -1
  return { ...fields, take, grade, ...motion(move, phase, fields, raw.beats, raw.taps), scene, reduced, pressure, aspect }
}

async function render(f, announce) {
  const limit = f.pressure ? 448 : 640
  const h = Math.round(Math.min(limit / f.aspect, limit * 9 / 16))
  const w = Math.min(limit, Math.round(h * f.aspect))
  if (width !== w || height !== h) {
    width = w
    height = h
    renderer.setSize(w, h, false)
    camera.aspect = w / h
  }
  for (const key of Object.keys(drive)) drive[key].value = f[key]
  let world = scenes.get(f.scene)
  if (!world) {
    // Return control to the WK bridge before allocating a new scene.
    await new Promise(resolve => setTimeout(resolve, 0))
    if (failed || (pending && pending.scene !== f.scene)) return
    world = factories.get(f.scene)()
    scenes.set(f.scene, world)
  }
  world.update(camera, f)
  if (f.take && f.scene !== 43) {
    const a = 6.2831853 * f.take + f.beat * 0.13
    camera.rotateZ(Math.sin(a) * 0.074)
    camera.fov *= 0.92 + 0.068 * Math.cos(a * 0.71)
  }
  camera.updateProjectionMatrix()
  paint(renderer, world.scene, camera, w, h)
  if (announce) {
    // Give the native host a completed canvas before it unhides the view.
    if (renderer.backend.isWebGPUBackend) {
      const queue = renderer.backend.device.queue
      await queue.onSubmittedWorkDone()
      // Prime all three WK swapchain surfaces for a paused first frame.
      // The host can keep drawing the prior picture while these complete.
      for (let i = 0; i < 2; i++) {
        await new Promise(resolve => setTimeout(resolve, f.pressure ? 84 : 42))
        if (failed || (pending && pending.scene !== f.scene)) return
        paint(renderer, world.scene, camera, w, h)
        previousTime = performance.now()
        due = previousTime + 1000 / (f.pressure ? 12 : 24)
        await queue.onSubmittedWorkDone()
      }
    } else renderer.backend.gl?.flush()
    if (!failed && (!pending || pending.scene === f.scene)) post('painted:' + f.scene)
  }
}

// A request replaces any older unpainted one. There is no animation loop,
// interval timer or source of motion independent of the transport in Swift.
function pump() {
  if (!pending || !ready || failed || busy) return
  const now = performance.now()
  const first = pending.scene !== previous?.scene || pending.aspect !== previous?.aspect ||
    pending.pressure !== previous?.pressure || now - previousTime > 500
  if (previous && Object.keys(pending).every(k => pending[k] === previous[k])) {
    if (first) post('painted:' + pending.scene)
    previousTime = now
    pending = undefined
    return
  }
  if (!first && now + 0.5 < due) {
    if (!timer) timer = setTimeout(() => { timer = undefined; pump() }, Math.ceil(due - now))
    return
  }
  const next = pending
  pending = undefined
  previousTime = now
  due = now + 1000 / (next.pressure ? 12 : 24)
  previous = next
  busy = true
  render(next, first).catch(fail).finally(() => { busy = false; pump() })
}

window.relayFrame = raw => {
  if (failed || !raw || !factories.has(raw.scene)) return
  pending = frame(raw)
  pump()
}

async function init() {
  const canvas = document.getElementById('stage')
  if (!canvas) throw new Error('missing stage canvas')
  renderer = new T.WebGPURenderer({
    canvas, antialias: false, alpha: false, stencil: false, powerPreference: 'low-power'
  })
  renderer.onDeviceLost = () => fail('projector device lost')
  canvas.addEventListener('webglcontextlost', () => fail('projector context lost'))
  await renderer.init()
  renderer.setPixelRatio(1)
  renderer.toneMapping = T.ACESFilmicToneMapping
  renderer.toneMappingExposure = 1.09
  renderer.backend.device?.addEventListener('uncapturederror', event => fail(event.error))
  paint = optics()
  ready = true
  post('ready:' + (renderer.backend.isWebGPUBackend ? 'WebGPU' : 'WebGL'))
  pump()
}
init().catch(fail)
