import * as T from 'three/webgpu'
import { RoundedBoxGeometry } from 'three/addons/geometries/RoundedBoxGeometry.js'
import { abs, cos, float, mix, positionWorld, pow, smoothstep, uv, vec2, vec3 } from 'three/tsl'
import { bell, drive, field, install, strips, surface, tau } from './studio.mjs'

export function furnace() {
  const scene = new T.Scene()
  scene.background = new T.Color(0x0a0302)
  const red = vec3(1.18, 0.086, 0.009), gold = vec3(1.26, 0.48, 0.054)
  const clock = drive.seconds
  const p = positionWorld.xy
  const radius = p.length()
  const power = drive.low.mul(0.82).add(drive.hit.mul(0.52)).add(drive.lift.mul(0.43)).add(0.72)
  const drift = vec2(clock.mul(-0.24), clock.mul(0.71))
  const billow = field(p.mul(1.3).add(drift)).xy
  const flame = field(p.mul(3.41).add(billow.mul(1.84)).sub(drift)).r
  const ash = field(p.mul(13.1).add(flame).add(drift.mul(1.8))).b
  const hot = flame.mul(0.55).add(ash.mul(0.15)).add(billow.x.mul(0.3))
  const throat = bell(radius.sub(1.82), 1.32).add(bell(radius.sub(3.57), 4.3).mul(0.47))
  const grate = mix(red, gold, smoothstep(0.32, 0.79, hot)).mul(power).mul(hot.mul(3.68).add(0.28))
  install(scene, new T.PlaneGeometry(23, 23), surface(grate.mul(throat).add(vec3(0.017, 0.0023, 0.001))))
    .position.z = -1.81

  const polished = strips(vec3(0.36, 0.32, 0.29), red)
  const pitting = field(p.mul(32).add(positionWorld.z.mul(15))).r
  const grooves = cos(radius.mul(88)).mul(0.10).add(0.74)
  const casting = field(p.mul(4.7)).b.mul(0.36).add(0.38)
  const face = polished.mul(pitting.mul(0.35).add(0.52)).mul(grooves).mul(casting)
  const lit = face.mul(0.5).add(red.mul(bell(radius.sub(2.54), 6.3)).mul(power).mul(0.23))
  const double = { side: T.DoubleSide }
  const shell = surface(lit, double)
  const outer = surface(face.mul(0.38).add(vec3(0.019, 0.004, 0.002)), double)
  const ring = (r, thickness, z, mat) => {
    install(scene, new T.TorusGeometry(r, thickness, 10, 100), mat).position.z = z
  }
  ring(3.37, 0.43, -0.61, shell)
  ring(3.23, 0.24, 0.61, shell)
  ring(3.69, 0.081, 0.53, shell)
  ring(4.39, 0.54, 0.29, outer)
  ring(3.93, 0.028, 0.93, surface(red.mul(power).mul(0.84)))
  ring(2.94, 0.037, 0.55, surface(gold.mul(power).mul(0.93)))
  install(scene, new T.RingGeometry(4.18, 14, 96), outer).position.z = 0.41
  const nose = install(scene, new T.SphereGeometry(0.73, 48, 22), surface(face.add(red.mul(0.012))))
  nose.position.z = 0.66
  nose.scale.z = 1.53
  ring(0.78, 0.098, 0.82, shell)
  ring(0.91, 0.019, 0.77, surface(gold.mul(power)))
  ring(0.49, 0.045, 1.53, outer)
  ring(0.31, 0.011, 1.67, surface(red.mul(power).mul(0.81)))
  ring(4.32, 0.023, 0.86, shell)
  ring(4.48, 0.015, 0.83, shell)

  const dummy = new T.Object3D()
  const hub = install(scene, new T.CylinderGeometry(0.031, 0.044, 0.067, 6), shell, 12)
  for (let j = 0; j < hub.count; j++) {
    const a = tau * j / hub.count
    dummy.position.set(Math.cos(a) * 0.39, Math.sin(a) * 0.39, 1.604)
    dummy.rotation.set(Math.PI / 2, 0, a)
    dummy.updateMatrix()
    hub.setMatrixAt(j, dummy.matrix)
  }
  hub.instanceMatrix.needsUpdate = true
  const bladeLight = bell(abs(uv().y.sub(0.5)).sub(0.46), 23).mul(red).mul(power).mul(0.29)
  const cutting = surface(lit.add(bladeLight), double)
  const rotor = (count, rad, depth, tilt, material) => {
    const mesh = install(scene, new RoundedBoxGeometry(2.29, 0.21, 0.103, 1, 0.035), material, count)
    for (let j = 0; j < count; j++) {
      const a = j * tau / count
      dummy.position.set(Math.cos(a) * rad, Math.sin(a) * rad, depth)
      dummy.rotation.set(tilt, 0.047, a + 0.24, 'ZYX')
      dummy.updateMatrix()
      mesh.setMatrixAt(j, dummy.matrix)
    }
    mesh.instanceMatrix.needsUpdate = true
    return mesh
  }
  const front = rotor(32, 1.83, 0.47, 0.94, cutting)
  const rear = rotor(45, 1.98, -0.64, -0.63, outer)
  const cap = install(scene, new T.CylinderGeometry(0.058, 0.067, 0.09, 6), surface(face), 56)
  for (let j = 0; j < cap.count; j++) {
    const a = tau * j / cap.count
    dummy.position.set(Math.cos(a) * 3.23, Math.sin(a) * 3.23, 0.854)
    dummy.rotation.set(Math.PI / 2, 0, a)
    dummy.updateMatrix()
    cap.setMatrixAt(j, dummy.matrix)
  }
  cap.instanceMatrix.needsUpdate = true

  const flare = pow(float(1).sub(abs(uv().x.sub(0.5)).mul(2)), 2).mul(smoothstep(0, 0.83, uv().y))
  const cinder = surface(vec3(5.2, 1.64, 0.18).mul(flare).mul(power), {
    side: T.DoubleSide, transparent: true, blending: T.AdditiveBlending, depthWrite: false
  })
  const sparks = install(scene, new T.PlaneGeometry(1, 1), cinder, 350)
  const update = (camera, f) => {
    const t = f.seconds
    front.rotation.z = -t * 0.36 - f.beat * 0.026 - 0.13 * f.lift - 0.39 * f.spin
    hub.rotation.z = front.rotation.z
    rear.rotation.z = t * 0.28 + 0.095 * f.swipe
    sparks.count = f.pressure ? 152 : 350
    for (let j = 0; j < sparks.count; j++) {
      const seed = (j * 0.618034) % 1
      const age = (t * (0.27 + seed * 0.49) + (j * 0.414214) % 1) % 1
      const a = j * 2.39996 + 0.81 * age
      const r = 0.82 + 3.3 * age + 0.77 * Math.sin(j * 0.82)
      const size = Math.sin(age * Math.PI) * (0.43 + f.high * 0.51 + 0.28 * f.focus + seed * 0.46)
      dummy.position.set(Math.sin(a) * r + age * 1.15, Math.cos(a) * r + 0.23 * age * age,
        0.68 + age * 3.11 + 0.44 * Math.cos(j))
      dummy.scale.set((0.013 + 0.03 * seed) * size, (0.058 + 0.23 * seed) * size, 1)
      dummy.rotation.set(0, 0, -a - 0.45)
      dummy.updateMatrix()
      sparks.setMatrixAt(j, dummy.matrix)
    }
    sparks.instanceMatrix.needsUpdate = true
    camera.fov = 51 + Math.sin(0.43 * t) * 5.43 - 2.4 * f.hit
    camera.position.set(2.17 * Math.cos(t * 0.32), 2.43 * Math.sin(0.28 * t), 6.19 + Math.cos(0.41 * t))
    camera.lookAt(0.74 * Math.sin(t * 0.53), 0.74 * Math.cos(0.33 * t), 0)
    camera.rotateZ(t * 0.22 + 0.18 * f.swipe + 0.28 * f.spin)
  }
  return { scene, update }
}
