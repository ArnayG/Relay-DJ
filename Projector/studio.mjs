import * as T from 'three/webgpu'
import { cameraPosition, dot, exp2, float, fract, normalWorld, normalize,
  positionWorld, pow, reflect, saturate, sin, texture, uniform, uv, vec2, vec3 } from 'three/tsl'

export const tau = Math.PI * 2
export const drive = Object.fromEntries(
  ['grade','seconds', 'beat', 'hit', 'low', 'mid', 'high', 'cross', 'lift', 'swipe', 'focus'].map(k => [k, uniform(0)])
)

// One tile of reproducible, bilinearly interpolated material grain. Its four
// channels are independent, so turbulence can use uncorrelated octaves.
let grain
export function field(coord) {
  if (!grain) {
    let n = 0x4a876321
    const pixels = new Uint8Array(256 * 256 * 4)
    for (let i = 0; i < pixels.length; i++) {
      n ^= n << 13
      n ^= n >>> 17
      n ^= n << 5
      pixels[i] = n >>> 24
    }
    grain = new T.DataTexture(pixels, 256, 256)
    grain.wrapS = grain.wrapT = T.RepeatWrapping
    grain.magFilter = grain.minFilter = T.LinearFilter
    grain.needsUpdate = true
  }
  return texture(grain, coord.div(256))
}

export const bell = (value, width) => exp2(value.mul(value).mul(-width * width))
export function surface(light, options = {}) {
  const material = new T.MeshBasicNodeMaterial({ fog: false, ...options })
  material.colorNode = light
  return material
}

export function install(scene, geometry, material, count = 1) {
  const obj = count > 1 ? new T.InstancedMesh(geometry, material, count) : new T.Mesh(geometry, material)
  if (count > 1) {
    obj.instanceMatrix.setUsage(T.DynamicDrawUsage)
    obj.frustumCulled = false
  }
  scene.add(obj)
  return obj
}

// A moving strip source and a broad softbox for brushed or oxidized metals.
// Reflections track the actual camera and transformed per-instance normal.
export function strips(tint, accent) {
  const view = normalize(positionWorld.sub(cameraPosition))
  const n = normalize(normalWorld)
  const r = reflect(view, n)
  const fresnel = pow(saturate(dot(n, view).add(1)), 3)
  const phase = r.x.add(sin(drive.seconds.mul(0.43)).mul(0.47)).add(drive.swipe.mul(0.21))
  const bands = bell(phase, 8).mul(0.58).add(bell(phase.sub(0.13), 54).mul(1.8))
    .add(bell(phase.add(0.036), 84))
  const sky = bell(r.y.sub(0.59), 3.1).mul(0.56)
  const bank = bell(r.y.add(0.48), 17).mul(drive.low.mul(0.44).add(0.49))
  const fill = vec3(0.008, 0.013, 0.017)
  return fill.add(tint.mul(bands.add(sky)).mul(fresnel.mul(0.53).add(0.55)))
    .add(accent.mul(bank)).add(tint.mul(fresnel).mul(0.09))
}

// A single small HDR texture. Do the optical spread and exposure together
// in the final pass to keep bandwidth down on integrated graphics.
export function optics() {
  const target = new T.RenderTarget(2, 2, { type: T.HalfFloatType, samples: 0 })
  const size = uniform(new T.Vector2(2, 2))
  const pixel = uv()
  const centered = pixel.sub(0.5)
  const sample = texture(target.texture, pixel)
  let film = sample.rgb.mul(0.48)
  for (const [x, y] of [[1, 1], [1, -1], [-1, 1], [-1, -1]]) {
    film = film.add(sample.sample(pixel.add(vec2(x * 0.53, y * 0.53).div(size))).rgb.mul(0.13))
  }
  let flare = vec3(0)
  for (let i = 0; i < 12; i++) {
    const a = i * 2.39996323
    const radius = 1.25 + i * 0.79
    const shift = vec2(Math.cos(a) * radius, Math.sin(a) * radius)
    const color = sample.sample(pixel.add(shift.div(size))).rgb
    flare = flare.add(color.min(9).mul(0.035 - i * 0.0022))
  }
  const fade = float(1).sub(dot(centered, centered).mul(0.94))
  const exposure = drive.hit.mul(0.085).add(drive.focus.mul(0.24)).add(0.91)
  const whiteBalance = vec3(0.93, 0.99, 1.05).add(vec3(0.14, 0.016, -0.11).mul(drive.cross))
  const code = drive.grade.max(0)
  const rgb = vec3(code.div(65536).floor(), code.div(256).floor().mod(256), code.mod(256)).div(255)
  const grade = drive.grade.lessThan(0).select(vec3(1),rgb.mul(0.51).add(0.736))
  const print = film.mul(0.79).add(flare).mul(fade).mul(exposure).mul(whiteBalance).mul(grade)
  const noise = field(pixel.mul(size).add(fract(drive.seconds.mul(3.94)).mul(127))).a.sub(0.5)
  const light = print.add(noise.mul(print.max(0.004).sqrt()).mul(0.049)).max(0)
  const quad = new T.QuadMesh(surface(light, { depthTest: false, depthWrite: false }))
  return (renderer, scene, camera, width, height) => {
    if (target.width !== width || target.height !== height) {
      target.setSize(width, height)
      size.value.set(width, height)
    }
    renderer.setRenderTarget(target)
    renderer.render(scene, camera)
    renderer.setRenderTarget(null)
    quad.render(renderer)
  }
}
