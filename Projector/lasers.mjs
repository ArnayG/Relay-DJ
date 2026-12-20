import * as T from 'three/webgpu'
import { abs, attribute, cameraPosition, cos, dot, exp2, float, fract, mix, normalWorld, normalize, positionWorld,
  pow, sin, smoothstep, uv, vec2, vec3 } from 'three/tsl'
import { bell, drive, field, install, surface, tau } from './studio.mjs'

const teal = [0.012, 0.94, 0.74], amber = [1.32, 0.42, 0.049]
const violet = [0.44, 0.093, 1.5], ice = [0.76, 0.84, 1.24]
const { sin: s, cos: c, PI } = Math
const chase = phase => (0.5 + 0.5 * c(phase)) ** 3
const p = positionWorld

// Every emitter has one 3D ribbon facing the camera along its length and
// one virtual image under the floor. Batching the ribbons and their pools
// separately keeps the whole light plot to two transparent draw calls.
function quads(scene, capacity, light) {
  const g = new T.BufferGeometry()
  const points = new T.BufferAttribute(new Float32Array(capacity * 12), 3)
  const tints = new T.BufferAttribute(new Float32Array(capacity * 12), 3)
  const coords = new Float32Array(capacity * 8)
  const triangles = []
  for (let i = 0; i < capacity; i++) {
    coords.set([0, 0, 1, 0, 0, 1, 1, 1], i * 8)
    const a = i * 4
    triangles.push(a, a + 1, a + 2, a + 2, a + 1, a + 3)
  }
  g.setIndex(triangles)
  g.setAttribute('position', points.setUsage(T.DynamicDrawUsage))
  g.setAttribute('radiance', tints.setUsage(T.DynamicDrawUsage))
  g.setAttribute('uv', new T.BufferAttribute(coords, 2))
  const material = surface(light.mul(attribute('radiance', 'vec3')), {
    transparent: true, side: T.DoubleSide, blending: T.AdditiveBlending, depthWrite: false
  })
  material.forceSinglePass = true
  install(scene, g, material).frustumCulled = false
  let cursor = 0
  return {
    push(x, y, z, dx, dy, dz, u, v, w, du, dv, dw, rgb, strength) {
      const a = cursor
      points.setXYZ(a, x - dx, y - dy, z - dz)
      points.setXYZ(a + 1, x + dx, y + dy, z + dz)
      points.setXYZ(a + 2, u - du, v - dv, w - dw)
      points.setXYZ(a + 3, u + du, v + dv, w + dw)
      for (let i = a; i < a + 4; i++) {
        tints.setXYZ(i, rgb[0] * strength, rgb[1] * strength, rgb[2] * strength)
      }
      cursor += 4
    },
    commit() {
      g.setDrawRange(0, cursor * 1.5)
      points.needsUpdate = tints.needsUpdate = true
      cursor = 0
    }
  }
}


// Two shallow layers of stage haze share the air current in the beams. The
// cast from the lower heads sits close to the ground and spreads sideways.
function atmosphere(scene, round) {
  const tint = round ? vec3(...teal) : vec3(...violet)
  const accent = round ? vec3(...amber) : vec3(...ice)
  const horizontal = uv().x.sub(0.5).mul(22)
  const depth = p.z.mul(0.13)
  const air = smoke(p.mul(1.21))
  const drift = vec2(drive.seconds.mul(0.29), drive.seconds.mul(0.083))
  const q = vec2(p.x.add(p.z.mul(0.46)), p.y.mul(2.28)).mul(0.39)
  const pockets = field(q.add(drift).add(air.mul(0.72))).b
  const cloud = air.mul(0.44).add(pockets.mul(0.56))
  const base = bell(p.y.sub(0.72).sub(air.mul(1.23)), 0.61)
  const bank = bell(horizontal.sub(sin(drive.beat.mul(0.34).add(depth)).mul(4.78)), 0.29)
  const shaft = bell(p.y.sub(4.2), 0.25).mul(bank).mul(0.34)
  const density = base.mul(pockets.mul(0.74).add(0.41)).add(shaft)
    .mul(smoothstep(-0.06, 0.69, p.y)).mul(bell(horizontal, 0.089))
  const light = mix(tint, accent, bank.mul(0.72)).mul(pow(cloud, 2.5))
  const color = light.mul(density).mul(drive.low.mul(0.113).add(0.127))
  const mist = surface(color, { transparent: true, blending: T.AdditiveBlending, depthWrite: false })
  const layers = install(scene, new T.PlaneGeometry(29, 13), mist, 2)
  const pose = new T.Object3D()
  return (angle, pressure) => {
    layers.count = pressure ? 1 : 2
    for (let i = 0; i < layers.count; i++) {
      const z = round ? i * 8.61 - 5.72 : i * 12.31 - 11.09
      pose.position.set(s(angle) * z, 6.5, c(angle) * z)
      pose.rotation.y = angle
      pose.updateMatrix()
      layers.setMatrixAt(i, pose.matrix)
    }
    layers.instanceMatrix.needsUpdate = true
  }
}

// Frozen turbulence is advected with the air, independent of scanner
// angles. A beam sweeping through a dense pocket briefly turns milky.
function smoke(point) {
  const drift = vec2(drive.seconds.mul(-0.23), drive.seconds.mul(0.139))
  const q = point.xy.add(point.z.mul(vec2(0.471, -0.385)))
  const curl = field(q.mul(0.44).add(drift)).xy
  const cloud = field(q.mul(0.66).add(curl.mul(0.93)).add(drift)).b
  const haze = field(q.mul(1.97).add(curl).add(drift.mul(1.34))).r
  return cloud.mul(0.5).add(haze.mul(0.27)).add(curl.y.mul(0.23))
}

function lighting(scene) {
  const mirror = float(1).sub(smoothstep(-0.035, 0, p.y))
  const ray = p.sub(cameraPosition)
  const wet = cameraPosition.xz.add(ray.xz.mul(cameraPosition.y.div(ray.y.negate().max(0.025))))
  const flecks = field(wet.mul(vec2(6.62, 29.4)))
  const ripple = field(wet.mul(vec2(1.8, 4.84)).add(flecks.xz.mul(0.52)))
  const polish = smoothstep(0.26, 0.71, field(wet.mul(0.64).add(ripple.xz.mul(0.26))).b)
  const distortion = flecks.b.sub(0.5).add(ripple.y.sub(0.5).mul(1.23))
    .mul(float(1).sub(polish.mul(0.75)))
  const t = uv().x.mul(2).sub(1)
  const offset = t.add(distortion.mul(mirror).mul(0.24))
  const core = bell(offset, 31).mul(1.58).add(bell(offset, 11).mul(0.178))
  const bleed = bell(t, 3.47).mul(0.051).add(bell(t, 1.95).mul(0.011))
  const size = uv().y
  const bloom = bell(size, 5.1).mul(0.83).add(bell(size.sub(1), 7.5).mul(0.23)).add(0.87)
  const cloud = smoke(vec3(p.x, abs(p.y), p.z))
  const floor = ripple.r.mul(flecks.a).mul(0.42).add(0.056).mul(polish.mul(0.72).add(0.51))
  const transmission = mix(float(1), floor, mirror)
  const extinction = exp2(ray.length().mul(-0.068))
  const radiation = core.add(bleed).mul(bloom).mul(transmission).mul(cloud.mul(1.54).add(0.13)).mul(extinction)
  const beams = quads(scene, 256, radiation)

  const q = uv().mul(2).sub(1)
  const radius = q.length()
  const corona = bell(radius, 2.52).mul(0.26).add(bell(radius, 7.57).mul(1.14)).add(bell(radius, 23.4).mul(11))
  const streak = bell(q.y, 76).mul(bell(q.x, 2.12)).mul(0.89)
  const lens = corona.add(streak).mul(float(1).sub(smoothstep(0.81, 1, radius)))
  const spots = quads(scene, 256, lens.mul(extinction).mul(1.21))

  const right = new T.Vector3(), up = new T.Vector3()
  let eye, scale
  function aim(camera, f) {
    eye = camera.position
    right.set(1, 0, 0).applyQuaternion(camera.quaternion)
    up.set(0, 1, 0).applyQuaternion(camera.quaternion)
    scale = Math.tan(camera.fov * PI / 360) * (f.pressure ? 0.119 : 0.094)
  }
  function lamp(x, y, z, rgb, strength, width = 1.36) {
    const h = width * 0.72
    const dx = right.x * width, dy = right.y * width, dz = right.z * width
    spots.push(x - up.x * h, y - up.y * h, z - up.z * h, dx, dy, dz,
      x + up.x * h, y + up.y * h, z + up.z * h, dx, dy, dz, rgb, strength)
  }
  function line(x, y, z, u, v, w, rgb, strength, spread) {
    const dx = u - x, dy = v - y, dz = w - z
    const a = eye.x - x, b = eye.y - y, d = eye.z - z
    const nx = dy * d - dz * b, ny = dz * a - dx * d, nz = dx * b - dy * a
    const length = Math.sqrt(nx * nx + ny * ny + nz * nz)
    if (length < 0.001) return
    const width = scale * spread / length
    const wa = width * Math.sqrt(a * a + b * b + d * d) * 0.74
    const wb = width * Math.hypot(a - dx, b - dy, d - dz) * 1.24
    beams.push(x, y, z, nx * wa, ny * wa, nz * wa, u, v, w, nx * wb, ny * wb, nz * wb, rgb, strength)
  }
  function beam(x, y, z, u, w, rgb, strength, spread = 1) {
    line(x, y, z, u, 0, w, rgb, strength, spread)
    line(x, -y, z, u, 0, w, rgb, strength * 1.1, spread * 1.33)
    spots.push(u, 0.021, w - 1.48, 0.78, 0, 0, u, 0.021, w + 1.48, 0.78, 0, 0, rgb, strength * 0.92)
  }
  return { aim, lamp, beam, commit() { beams.commit(); spots.commit() } }
}

// Static architectural members share one mesh. The narrow highlight comes
// from a moving source along the rafters, visible even between beat accents.
function construction(scene, tint, accent) {
  const matrices = []
  const dummy = new T.Object3D()
  const axis = new T.Vector3(0, 1, 0), path = new T.Vector3()
  function box(x, y, z, w, h, d, heading = 0) {
    dummy.position.set(x, y, z)
    dummy.rotation.set(0, heading, 0)
    dummy.scale.set(w, h, d)
    dummy.updateMatrix()
    matrices.push(dummy.matrix.clone())
  }
  function brace(x, y, z, u, v, w, thickness) {
    path.set(u - x, v - y, w - z)
    dummy.position.set((x + u) * 0.5, (y + v) * 0.5, (z + w) * 0.5)
    dummy.scale.set(thickness, path.length(), thickness)
    dummy.quaternion.setFromUnitVectors(axis, path.normalize())
    dummy.updateMatrix()
    matrices.push(dummy.matrix.clone())
  }
  function finish() {
    const grain = field(p.xy.mul(6.63).add(p.z.mul(4.2)))
    const gleam = abs(normalWorld.x).mul(0.14).add(abs(normalWorld.y).mul(0.33)).add(0.037)
    const falloff = p.sub(cameraPosition).length().mul(0.0024)
    const wash = pow(cos(p.x.mul(0.42).add(p.z.mul(0.41)).sub(drive.beat.mul(tau / 16))).mul(0.5).add(0.5), 4)
    const patina = mix(tint.mul(0.12), accent.mul(0.17), wash)
    const face = patina.mul(gleam).mul(grain.r.mul(0.65).add(0.52))
    const veil = tint.mul(falloff).mul(smoke(p).mul(0.22).add(0.08))
    const iron = surface(face.add(veil))
    const frame = install(scene, new T.BoxGeometry(), iron, matrices.length)
    matrices.forEach((m, i) => frame.setMatrixAt(i, m))
    frame.instanceMatrix.setUsage(T.StaticDrawUsage)
    frame.instanceMatrix.needsUpdate = true
    return iron
  }
  return { box, brace, finish }
}

function concrete(scene, tint, accent, round) {
  const surfacePoint = p.xz
  const fine = field(surfacePoint.mul(vec2(19, 35)))
  const stain = field(surfacePoint.mul(1.3).add(fine.yz.mul(0.37)))
  const sheen = field(surfacePoint.mul(0.38)).x
  const dark = smoothstep(0.11, 0.16, fract(p.x.mul(0.44))).mul(0.19).add(0.81)
  const moving = cos(drive.seconds.mul(0.68).add(p.x.mul(0.42)).add(p.z.mul(0.59)))
  const wetness = fine.y.mul(0.5).add(stain.z.mul(0.55)).add(sheen.mul(0.5))
  const pool = round ? bell(p.xz.length().sub(4.3), 0.46) : bell(abs(p.x).sub(4.18), 0.54)
  const inlay = round ? bell(p.xz.length().sub(6.35), 26) : bell(abs(p.x).sub(5.48), 23)
  const color = mix(tint, accent, moving.mul(0.37).add(0.5))
  const level = drive.mid.mul(0.31).add(0.74)
  const gloss = pow(wetness, 5).mul(pool.mul(0.053).add(0.011)).add(inlay.mul(0.137))
  const floor = color.mul(gloss).mul(dark).mul(level).add(vec3(0.002, 0.0027, 0.0033))
  const slab = install(scene, new T.PlaneGeometry(90, 100), surface(floor, { depthWrite: false }))
  slab.rotation.x = -PI / 2
  // The virtual beams behind this surface remain visible. Their shader
  // evaluates the concrete's roughness at the actual reflection point.
  slab.renderOrder = 1
}

function drum(scene) {
  const aqua = vec3(...teal), brass = vec3(...amber)
  const frame = construction(scene, aqua, brass)
  const rp = 15.8
  const roof = 11.3
  const height = 7.6
  const clock = drive.beat.mul(tau / 16)
  const lambda = uv().x.mul(tau)
  const slats = fract(uv().x.mul(224)).sub(0.5).abs()
  const bay = fract(uv().x.mul(32)).sub(0.5).abs()
  const shaft = pow(cos(lambda.mul(5).sub(clock)).mul(0.5).add(0.5), 5)
  const wall = bell(p.y.sub(2.85), 0.58).add(bell(p.y.sub(7.8), 0.7).mul(0.52))
  const turquoise = aqua.mul(wall).mul(shaft.mul(0.34).add(0.034)).mul(smoke(p).add(0.3))
  const lintel = smoothstep(0.06, 0.11, abs(fract(p.y.mul(0.61)).sub(0.5)))
  const grate = lintel.mul(0.23).add(0.77).mul(smoothstep(0.039, 0.21, slats).mul(smoothstep(0.02, 0.09, bay)))
  const apron = brass.mul(bell(p.y.sub(1.34), 24)).mul(shaft.mul(1.4).add(0.12))
  const cladding = turquoise.mul(grate).add(apron).add(vec3(0.006, 0.011, 0.014))
  const shell = install(scene, new T.CylinderGeometry(rp, rp, 14, 64, 1, true),
    surface(cladding, { side: T.BackSide }))
  shell.position.y = 6.3

  for (let j = 0; j < 32; j++) {
    const a = j * tau / 32
    const x = s(a), z = c(a), lead = a + tau / 32
    frame.box(x * 15.1, 5.65, z * 15.1, 0.44, 11.32, 0.68, a)
    frame.box(x * 14.83, 5.65, z * 14.83, 0.56, 11.32, 0.068, a)
    frame.brace(15 * x, roof, 15 * z, 1.24 * x, roof, 1.24 * z, 0.24)
    frame.brace(14.8 * x, 4.9, 14.8 * z, 14.8 * s(lead), 7.1, 14.8 * c(lead), 0.096)
    frame.brace(4.4 * x, height + 0.28, 4.4 * z, 4.4 * s(lead), height + 0.79, 4.4 * c(lead), 0.062)
    frame.box(4.4 * x, height + 0.14, 4.4 * z, 0.32, 0.24, 0.44, a)
    if (j % 4 === 0) {
      frame.brace(4.4 * x, height + 0.78, 4.4 * z, 5.37 * x, roof, 5.37 * z, 0.04)
      frame.brace(4.4 * x, height + 0.78, 4.4 * z, 2.13 * x, height + 1.18, 2.13 * z, 0.079)
    }
  }
  const iron = frame.finish()
  const hoop = (r, y, w, material) => {
    const mesh = install(scene, new T.TorusGeometry(r, w, 8, 112), material)
    mesh.rotation.x = PI / 2
    mesh.position.y = y
  }
  const chaseLED = pow(cos(uv().x.mul(tau * 4).add(clock)).mul(0.5).add(0.5), 4)
  const lens = abs(dot(normalize(normalWorld), normalize(cameraPosition.sub(p))))
  const warm = surface(brass.mul(chaseLED.mul(1.15).add(0.24)).mul(drive.mid.add(0.49)).mul(lens))
  const cool = surface(aqua.mul(chaseLED.mul(0.93).add(0.15)))
  hoop(14.73, 4.75, 0.16, iron)
  hoop(14.65, 4.53, 0.058, warm)
  hoop(14.73, 7.24, 0.18, iron)
  hoop(4.4, height + 0.28, 0.114, iron)
  hoop(4.4, height + 0.77, 0.086, iron)
  hoop(4.54, height + 0.28, 0.026, warm)
  hoop(4.23, height + 0.22, 0.021, cool)
  hoop(2.1, height + 1.13, 0.127, iron)
  hoop(2.1, height + 0.95, 0.037, cool)
  concrete(scene, aqua, brass, true)
}

export function iris() {
  const scene = new T.Scene()
  scene.background = new T.Color(0x040807)
  drum(scene)
  const rig = lighting(scene)
  const air = atmosphere(scene, true)
  function update(camera, f) {
    const t = f.seconds
    const orbit = t * 0.137 + 0.26 * s(t * 0.34) + f.spin * 0.41
    const r = 12.69 + 0.69 * s(t * 0.31) - 0.37 * f.focus
    camera.fov = 57.6 + 2.1 * c(t * 0.39) - 1.74 * f.lift
    camera.position.set(r * s(orbit), 1.69 + 1.08 * c(t * 0.27), r * c(orbit))
    camera.lookAt(0.42 * c(t * 0.43), 3.83 + 0.26 * s(t * 0.56), 0.25 * s(t * 0.39))
    camera.rotateZ(0.023 * s(t * 0.33) + 0.035 * f.swipe)
    rig.aim(camera, f)
    air(orbit, f.pressure)
    const bar = f.beat * tau / 8
    const open = 0.5 + 0.5 * s(bar / 4)
    const turn = 1.79 * s(bar / 3) + f.spin * 0.84
    const iris = chase(bar / 4 + PI)
    const cut = chase(bar / 3 - 0.72)
    const petals = chase(bar / 2 + 0.47)
    const warm = 1 - 0.92 * chase(bar / 4 - 3.68)
    const cool = 1 - 0.87 * chase(bar / 4 - 1.02)
    for (let i = 0; i < 32; i++) {
      const a = tau * i / 32
      const x = 4.4 * s(a), z = 4.4 * c(a)
      const focus = chase(a * 3 - bar)
      const force = 0.54 + 0.48 * f.low + 0.18 * f.hit + 0.74 * focus
      const yaw = a + turn + (0.24 + petals * 0.58) * s(a * 4 + bar) + f.swipe * 0.4
      const radius = 2.78 + 3.91 * open + 0.81 * s(a * 2 - bar * 0.5) + 1.94 * iris + f.lift * 0.65
      const leaf = 1 - cut * 0.91 * (0.5 + 0.5 * c(a * 4 + bar))
      const beam = force * warm * leaf * (0.54 + 0.59 * open + 0.27 * s(a * 2 - bar))
      rig.lamp(x, 7.6, z, amber, beam, 1.22)
      rig.beam(x, 7.6, z, radius * s(yaw), radius * c(yaw), amber, beam)
      // A closely spaced satellite comb opens into two counterrotating
      // ruled surfaces. The top ring stays fixed throughout the sweep.
      const flare = 0.12 + (1 - open) * 0.78 + 0.21 * f.mid
      const opposite = a - 1.77 - turn * 0.7 + 0.31 * s(2 * a - bar)
      const reach = 4.25 + 2.15 * c(bar / 3) + (0.87 + iris) * s(4 * a + bar) + f.focus * 0.64
      const blue = cool * (0.74 + f.mid * 0.46 + f.high * 0.25) * (0.17 + flare * 0.58 + 0.93 * chase(4 * a + bar))
      rig.lamp(x, 7.6, z, teal, blue * 0.54, 1.02)
      rig.beam(x, 7.6, z, reach * s(opposite), reach * c(opposite), teal, blue, 0.93)
      if (i % 2 === 0 && !f.pressure) {
        rig.beam(x, 7.6, z, reach * s(opposite + flare), reach * c(opposite + flare), teal, blue * 0.47, 0.69)
      }
    }
    for (let i = 0; i < 16; i++) {
      const a = tau * i / 16
      const x = 2.1 * s(a), z = 2.1 * c(a)
      const yaw = a + PI + s(bar / 2) * 0.86
      const radius = 0.71 + 1.14 * open + 4.79 * iris + 0.46 * s(2 * a + bar)
      const blue = (0.13 + 0.63 * chase(2 * a + bar) + 0.19 * f.high) * (0.36 + cool * 0.71)
      rig.lamp(x, 8.48, z, teal, blue)
      rig.beam(x, 8.48, z, radius * s(yaw), radius * c(yaw), teal, blue, 1.13)
    }
    rig.commit()
  }
  return { scene, update }
}

function hangar(scene) {
  const lilac = vec3(...violet), white = vec3(...ice)
  const frame = construction(scene, lilac, white)
  const wallDepth = 50
  const width = 9.8
  const wave = cos(p.z.mul(0.57).sub(drive.beat.mul(tau / 16))).mul(0.5).add(0.5)
  const height = bell(p.y.sub(4.33), 0.29)
  const tile = abs(fract(p.z.mul(1.14)).sub(0.5))
  const shadow = smoothstep(0.018, 0.053, tile)
  const oxidized = field(p.zy.mul(vec2(16.42, 7.08)))
  const flood = height.mul(wave.mul(0.073).add(0.018)).mul(oxidized.b.mul(0.58).add(0.4))
  const strip = bell(p.y.sub(1.27), 23).mul(wave.mul(0.77).add(0.31))
  const vent = bell(p.y.sub(6.37), 5.7).mul(abs(sin(p.z.mul(32.34)))).mul(0.49)
  const side = surface(lilac.mul(flood.add(strip)).add(white.mul(vent)).mul(shadow).add(vec3(0.005, 0.007, 0.011)))
  const windows = smoothstep(0.063, 0.16, abs(fract(p.z.mul(0.83)).sub(0.5)))
  const skylight = bell(abs(p.x).sub(2.14), 1.07).mul(wave.mul(0.24).add(0.093))
  const ceiling = surface(white.mul(skylight).mul(windows).mul(smoke(p).add(0.18)).add(vec3(0.009, 0.008, 0.014)),
    { side: T.DoubleSide })
  for (const sign of [-1, 1]) {
    const wall = install(scene, new T.PlaneGeometry(wallDepth, 17), side)
    wall.position.set(sign * width, 7.45, -5)
    wall.rotation.y = -sign * PI / 2
    const roof = install(scene, new T.PlaneGeometry(11.58, wallDepth), ceiling)
    roof.position.set(sign * width / 2, 10.4, -5)
    roof.rotation.set(PI / 2, 0, -sign * 0.451, 'ZXY')
  }
  const bays = smoothstep(0.059, 0.122, abs(fract(p.x.mul(0.62)).sub(0.5)))
  const rack = smoothstep(0.035, 0.061, abs(fract(p.y.mul(0.73)).sub(0.5)))
  const solar = bell(p.x, 0.33).mul(bell(p.y.sub(2.69), 0.27))
  const spill = bell(p.x, 0.118).mul(bell(p.y.sub(4.01), 0.19))
  const window = white.mul(solar).mul(bays).mul(rack).mul(0.71).add(lilac.mul(spill).mul(0.25))
  const end = window.mul(smoke(p).add(0.36)).mul(drive.mid.mul(0.48).add(0.48))
  install(scene, new T.PlaneGeometry(23, 30), surface(end)).position.z = -28.91
  for (const sign of [-1, 1]) {
    frame.box(sign * 3.21, 5.4, -28.7, 0.28, 10.8, 0.26)
    frame.brace(sign * 6.47, 5.02, -28.6, sign * 3.21, 7.4, -28.6, 0.23)
    frame.brace(sign * 6.47, 2.63, -28.6, sign * 3.21, 5.02, -28.6, 0.23)
    frame.brace(sign * 6.47, 0.23, -28.6, sign * 3.21, 2.63, -28.6, 0.23)
  }
  for (let i = 0; i < 12; i++) {
    const z = 13.5 - i * 3.72
    for (const sign of [-1, 1]) {
      frame.box(9.12 * sign, 4.05, z, 0.61, 8.1, 0.26)
      frame.box(8.84 * sign, 4.05, z, 0.12, 8.1, 0.55)
      frame.box(9.11 * sign, 0.78, z, 1.06, 1.56, 0.85)
      frame.brace(9.24 * sign, 7.58, z, 0, 12.09, z, 0.48)
      frame.brace(9.15 * sign, 6.3, z, 0, 10.79, z, 0.13)
      frame.brace(8.9 * sign, 4.49, z, 6.26 * sign, 8.81, z, 0.28)
      for (let k = 0; k < 6; k++) {
        const h = k % 2 === 0 ? 0 : 1.25
        frame.brace(1.5 * k * sign, 10.79 - k * 0.733 + h, z,
          1.5 * (k + 1) * sign, 11.33 - k * 0.733 - h, z, 0.11)
      }
      frame.box(5.87 * sign, 7.52, z, 0.15, 1.4, 0.14)
      frame.box(5.87 * sign, 7.13, z, 0.49, 0.38, 0.67)
      frame.box(7.92 * sign, 1.33, z, 0.47, 0.68, 0.61)
      frame.box(7.92 * sign, 0.46, z, 0.64, 0.92, 0.82)
    }
    frame.box(0, 11.28, z, 0.27, 1.59, 0.28)
  }
  for (const sign of [-1, 1]) {
    frame.box(5.87 * sign, 7.65, -5.4, 0.26, 0.19, 42)
    frame.box(7.92 * sign, 0.84, -5.4, 0.73, 0.11, 42)
    frame.box(9.07 * sign, 5.68, -5.4, 0.93, 0.22, 42)
    frame.box(4.21 * sign, 10.26, -5.4, 0.19, 0.24, 42)
  }
  frame.finish()
  concrete(scene, lilac, white, false)
}

// A travelling pair of scanner banks. The footlights travel upstream
// against the overhead chase. The end wall opens into a fan on phrase turns.
export function vault() {
  const scene = new T.Scene()
  scene.background = new T.Color(0x090813)
  hangar(scene)
  const rig = lighting(scene)
  const air = atmosphere(scene, false)
  function update(camera, f) {
    const t = f.seconds, phrase = f.beat * tau / 16
    const push = 0.5 - 0.5 * c(phrase * 0.5)
    const open = chase(phrase * 0.5 + 1.39)
    const hush = chase(phrase * 0.5 - 0.65)
    camera.fov = 61 + 4.2 * c(t * 0.35) - f.lift * 3.4
    camera.position.set(2.13 * s(0.23 * t), 2.05 + 1.29 * c(0.39 * t), 10.64 + 3.48 * s(t * 0.21) - f.focus * 1.26)
    camera.lookAt(-0.83 * s(t * 0.38), 4.21 + 0.62 * c(t * 0.23), -9)
    camera.rotateZ(0.027 * s(t * 0.53) + 0.048 * f.swipe + f.spin * 0.13)
    rig.aim(camera, f)
    air(0, f.pressure)
    for (let i = 2; i < 12; i++) {
      const z = 13.5 - i * 3.72
      const drive = chase(0.89 * i - phrase * 2)
      const bank = (0.36 + 0.34 * f.low + 0.84 * drive + 0.22 * f.hit) * (1 - 0.38 * hush)
      const reach = 3.97 + 3.01 * c(phrase * 0.78 - i * 0.36) - 8.71 * open
      for (const sign of [-1, 1]) {
        const x = sign * 5.87
        const port = s(phrase + i * 0.66 + sign * 0.74)
        const fan = 0.38 + push * 1.47 + f.high * 0.52 + f.lift * 0.79
        const yaw = 8.21 * Math.tanh((-reach * sign + 0.86 * port + f.swipe * 1.43) / 8.21)
        const advance = z + 1.61 * s(phrase * 0.81 + sign * 0.77 + i * 0.97)
        const power = bank * (1.06 + 0.33 * port + f.focus * 0.22)
        const tint = i % 3 === 0 ? ice : violet
        rig.lamp(x, 6.88, z, tint, power, 1.62)
        rig.beam(x, 6.88, z, yaw, advance, tint, power, 1.03)
        if (!f.pressure || i % 2 === 0) {
          for (const edge of [-1, 1]) {
            rig.beam(x, 6.88, z, yaw + edge * fan * sign, advance + edge * 0.56,
              tint, power * (0.41 + 0.08 * edge * port), 0.76)
          }
        }
        // Low rails rake across the floor, answering the upper fixtures.
        const glint = chase(i * 1.23 + phrase * 2)
        const kick = (0.087 + 0.69 * glint + push * 0.18 + f.mid * 0.15) * (1.04 - 0.73 * open)
        rig.lamp(sign * 7.7, 1.7, z, ice, kick, 1.81)
        rig.beam(sign * 7.7, 1.7, z, -sign * (1.72 + 4.31 * push), z + 3.4 + 2.1 * port, ice, kick, 0.81)
      }
    }
    for (let j = -8; j <= 8; j++) {
      const a = j / 8
      const width = 7.2 * s(phrase * 0.37) + f.swipe * 0.61 - 3.3 * open
      const force = (0.064 + 0.39 * push + 0.36 * open + 0.47 * chase(a * 5.74 - phrase)) * (0.73 + f.mid * 0.67)
      rig.beam(0.39 * j, 8.11, -26.4, a * width, 3.5 - 4.6 * c(phrase + a * 0.6),
        j % 2 === 0 ? violet : ice, force, 0.83)
    }
    rig.commit()
  }
  return { scene, update }
}
