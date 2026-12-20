import * as T from 'three/webgpu'
import { cos, float, mix, pow, smoothstep, uv, vec2, vec3 } from 'three/tsl'
import { bell, drive, field, install, strips, surface, tau } from './studio.mjs'

// A moving cable loom. Each cord has its own centerline and nine separately
// wound filaments. The mesh and index buffers stay allocated between frames.
export function undercurrent() {
  const scene = new T.Scene()
  scene.background = new T.Color(0x030710)
  const q = uv().sub(0.5).mul(2)
  const eddy = field(q.mul(9.2).add(drive.seconds.mul(0.14))).r
  const body = field(q.mul(3.5).add(eddy.mul(0.93)).sub(drive.seconds.mul(0.12))).g
  const b = field(q.mul(vec2(16.4, 12.7)).add(body.mul(4.27)).sub(drive.seconds.mul(0.29))).b
  const cloud = vec3(0.021, 0.137, 0.21).mul(body.mul(0.41).add(b.mul(0.19))).mul(bell(q.length(), 3.3))
  install(scene, new T.PlaneGeometry(196, 142), surface(cloud)).position.z = -34

  const groups = 7, lanes = 9, rows = 105, ring = 6
  const strands = groups * lanes
  const total = strands * rows * ring
  const position = new T.BufferAttribute(new Float32Array(total * 3), 3).setUsage(T.DynamicDrawUsage)
  const normal = new T.BufferAttribute(new Float32Array(total * 3), 3).setUsage(T.DynamicDrawUsage)
  const coords = new T.BufferAttribute(new Float32Array(total * 2), 2)
  const indices = new Uint16Array(strands * (rows - 1) * ring * 6)
  let cursor = 0
  for (let k = 0; k < strands; k++) {
    for (let j = 0; j < rows; j++) {
      const base = (k * rows + j) * ring
      for (let m = 0; m < ring; m++) {
        const a = base + m, b = base + (m + 1) % ring
        coords.setXY(a, j / (rows - 1), (k * 0.618034) % 1)
        if (j < rows - 1) {
          indices[cursor++] = a
          indices[cursor++] = a + ring
          indices[cursor++] = b
          indices[cursor++] = b
          indices[cursor++] = a + ring
          indices[cursor++] = b + ring
        }
      }
    }
  }
  const geometry = new T.BufferGeometry()
  geometry.setIndex(new T.BufferAttribute(indices, 1))
  geometry.setAttribute('position', position)
  geometry.setAttribute('normal', normal)
  geometry.setAttribute('uv', coords)

  const thread = uv().y
  const z = uv().x
  const tail = float(1).sub(smoothstep(0.33, 0.84, z))
  const wave = cos(z.mul(21.5).add(thread.mul(3.76)).add(drive.beat.mul(-tau / 8)))
  const glint = pow(wave.mul(0.5).add(0.5), 9)
  const fire = drive.hit.mul(0.36).add(drive.mid.mul(0.49)).add(drive.lift.mul(0.69)).add(0.41)
  const shell = strips(vec3(0.28, 0.47, 0.59), vec3(0.15, 0.31, 0.56))
  const tint = mix(vec3(0.012, 0.17, 0.37), vec3(0.32, 1.06, 1.14), smoothstep(0.46, 0.88, thread))
    .add(vec3(0.83, 0.26, 0.08).mul(smoothstep(0.968, 1, thread)))
  const flow = glint.mul(fire).mul(thread.mul(2.4).add(0.2))
  const veins = field(vec2(z.mul(119), thread.mul(191))).b
  const shine = tint.mul(flow.add(thread.mul(0.027))).add(shell.mul(0.65))
    .mul(veins.mul(0.19).add(0.82))
  const silk = install(scene, geometry, surface(shine.mul(tail).add(vec3(0.001, 0.007, 0.014))))
  silk.frustumCulled = false

  const circle = Array.from({ length: ring }, (_, j) => [Math.cos(j * tau / ring), Math.sin(j * tau / ring)])
  const path = new Float32Array(rows * 2)
  const update = (camera, f) => {
    const t = f.seconds
    const step = -34 / (rows - 1)
    for (let i = 0; i < groups; i++) {
      for (let lane = 0; lane < lanes; lane++) {
        const k = i * lanes + lane
        const seed = (k * 0.618034) % 1
        for (let j = 0; j < rows; j++) {
          const v = j / (rows - 1)
          const braid = i * tau / groups + v * 8.71 - 0.41 * t + 0.49 * Math.sin(v * 7.1 + t * 0.71 + i * 0.8)
          const wave = Math.cos(v * 17.3 - t * 1.42 + i * 0.37)
          const radius = 2.38 + 0.54 * wave + 0.29 * Math.sin(i * 1.75) - 0.24 * f.low - 0.4 * f.lift - 0.21 * f.focus
          const twist = lane * tau / lanes + v * 47.12 + i * 1.82 + t * 0.79 + f.spin * 1.52
          const sleeve = 0.26 + Math.sin(v * 14 + i * 0.57 + t * 0.23) * 0.189 + f.mid * 0.21
          path[j * 2] = radius * Math.cos(braid) + sleeve * Math.cos(twist)
            + 1.05 * Math.sin(v * 8 - 0.56 * t) + 0.39 * Math.cos(v * 11 + t * 0.5)
          path[j * 2 + 1] = radius * Math.sin(braid) + sleeve * Math.sin(twist)
            + 0.69 * Math.cos(v * 7.3 + 0.38 * t) + f.swipe * v
        }
        const rad = 0.024 + 0.047 * (seed ** 2) + f.high * 0.005
        const blade = lane % 3 === 0 ? 3.9 : 1.28
        for (let j = 0; j < rows; j++) {
          const next = Math.min(rows - 1, j + 1), prev = Math.max(0, j - 1)
          const dx = (path[2 * next] - path[2 * prev]) / (step * (next - prev))
          const dy = (path[2 * next + 1] - path[2 * prev + 1]) / (step * (next - prev))
          const base = (k * rows + j) * ring
          const winding = t * 0.29 + (j / rows) * 18.0 + lane * 0.44 + i
          const c = Math.cos(winding), s = Math.sin(winding)
          for (let m = 0; m < ring; m++) {
            const u = circle[m][0], v = circle[m][1]
            const nx = c * u / blade - s * v, ny = s * u / blade + c * v, nz = -nx * dx - ny * dy
            const scale = 1 / Math.sqrt(nx * nx + ny * ny + nz * nz)
            normal.setXYZ(base + m, nx * scale, ny * scale, nz * scale)
            position.setXYZ(base + m, path[j * 2] + rad * (c * u * blade - s * v),
              path[j * 2 + 1] + rad * (s * u * blade + c * v), 3.6 + j * step)
          }
        }
      }
    }
    normal.needsUpdate = position.needsUpdate = true
    camera.fov = 61 + 5.6 * Math.sin(t * 0.41) + 6 * f.low
    camera.position.set(Math.sin(-0.56 * t) + 0.26 * Math.cos(t * 0.49), 0.46 * Math.cos(t * 0.38), 3.43)
    camera.lookAt(Math.cos(t * 0.28) * 1.28, Math.sin(t * 0.61) * 0.87, -7)
    camera.rotateZ(t * 0.13 + 0.12 * f.swipe + 0.53 * f.spin)
  }
  return { scene, update }
}
