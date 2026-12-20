import * as T from 'three/webgpu'
import { RoundedBoxGeometry } from 'three/addons/geometries/RoundedBoxGeometry.js'
import { abs, float, fract, mix, positionWorld, pow, sin, smoothstep, vec2, vec3 } from 'three/tsl'
import { bell, drive, field, install, strips, surface, tau } from './studio.mjs'

// Rotating brass and nickel baffles around a black pool. Their virtual
// counterparts under the waterline share the same pivots in reverse.
export function parallax() {
  const scene = new T.Scene()
  scene.background = new T.Color(0x070909)
  const p = positionWorld
  const pearl = vec3(0.88, 0.96, 1)
  const gold = vec3(1, 0.59, 0.26)
  const y = abs(p.y)
  const sweep = sin(drive.seconds.mul(0.51)).mul(4.3).add(drive.swipe.mul(1.2))
  const source = bell(p.x.sub(sweep), 0.19)
  const intensity = drive.low.mul(0.69).add(drive.hit.mul(0.74)).add(0.67)
  const mist = field(vec2(p.x.mul(0.78), y.mul(1.18)).add(drive.seconds.mul(0.31))).x
  const glare = source.mul(bell(y.sub(3.22), 0.27)).mul(intensity)
  const falloff = bell(y.sub(2.64), 0.38)
  const aperture = smoothstep(0.06, 0.21, y).mul(float(1).sub(smoothstep(8.1, 11.62, y)))
  const curtains = smoothstep(0.04, 0.08, fract(p.x.mul(0.86))).mul(0.46).add(0.54)
  const backdrop = pearl.mul(glare.mul(1.43).add(falloff.mul(0.083))).mul(aperture)
    .mul(mist.mul(0.28).add(0.81)).mul(curtains)
    .add(gold.mul(bell(y.sub(0.68), 11)).mul(drive.mid.add(0.35)).mul(1.5))
  const vault = vec3(0.117, 0.169, 0.18).mul(bell(y.sub(8.4), 0.253))
    .mul(mist.mul(0.41).add(0.32)).mul(source.mul(0.82).add(0.43))
  const roof = smoothstep(0.025, 0.057, abs(fract(p.x.mul(0.43)).sub(0.5)))
  const ribs = smoothstep(0, 0.055, fract(y.mul(1.82))).mul(0.58).add(0.42)
  const atrium = backdrop.add(vault).mul(roof).mul(ribs)
  install(scene, new T.PlaneGeometry(108, 80), surface(atrium)).position.z = -8.9

  const grain = field(p.xy.mul(vec2(10, 55)).add(p.z.mul(18)))
  const stains = field(p.xy.mul(1.9).add(p.z)).x
  const oxidation = smoothstep(0.23, 0.82, stains.add(grain.z.mul(0.17)))
  const foil = strips(pearl, gold).mul(mix(vec3(1, 0.93, 0.84), vec3(0.37, 0.58, 0.54), oxidation))
    .mul(grain.r.mul(0.25).add(0.82)).mul(source.add(0.42))
  const led = bell(y.sub(0.37), 35).mul(gold).mul(intensity).mul(source.mul(0.71).add(0.12))
  const shoulder = smoothstep(0, 0.033, abs(fract(p.y.mul(2.3)).sub(0.5)))
  const patina = mix(vec3(0.008, 0.014, 0.014), vec3(0.021, 0.019, 0.015), stains)
  const finish = foil.mul(shoulder).add(led).mul(falloff.mul(0.65).add(0.27)).add(patina)
  const count = 65
  const fins = install(scene, new RoundedBoxGeometry(0.205, 1, 0.59, 1, 0.021), surface(finish), count * 2)
  const links = install(scene, new T.CylinderGeometry(0.031, 0.031, 1, 6),
    surface(strips(pearl, gold).mul(0.42)), count * 2)

  const chop = field(p.xz.mul(vec2(3.6, 24)).add(vec2(0, drive.seconds.mul(-2.7))))
  const ripple = field(p.xz.mul(vec2(1.3, 6.4)).add(chop.xy.mul(0.86)).add(drive.seconds.mul(0.89)))
  const streak = bell(p.x.sub(sweep.mul(0.55)).add(ripple.x.sub(0.5).mul(2.5)), 0.5)
  const water = vec3(0.003, 0.007, 0.008).add(pearl.mul(streak).mul(pow(ripple.y, 5)).mul(0.51))
    .add(gold.mul(pow(chop.g, 10)).mul(0.21))
  const varnish = surface(water, { transparent: true, depthWrite: false })
  varnish.opacityNode = ripple.a.mul(0.25).add(0.7)
  install(scene, new T.PlaneGeometry(120, 120), varnish).rotation.x = -Math.PI / 2

  const dummy = new T.Object3D()
  const update = (camera, f) => {
    const t = f.seconds
    for (let j = 0; j < count; j++) {
      const a = (j / (count - 1) - 0.5) * 3.35
      const phase = 4 * a - t * 0.95 + f.swipe * 0.54 + f.spin * 1.32
      const hinge = Math.sin(phase) * (0.38 + f.low * 0.16) + 0.107 * Math.cos(j * 0.74 - t)
      const opening = Math.cos(phase + 0.23 * j) * (0.8 + f.mid * 0.5)
      const height = 5.46 + opening + 0.31 * Math.sin(t * 0.88 + j * 0.68)
      const lift = Math.pow(0.5 + 0.5 * Math.cos(a * 6.2 - f.beat * tau / 8), 5)
      const center = height / 2 + 0.087 + lift * (0.75 + 0.24 * f.hit + f.focus * 0.63)
      dummy.position.set(Math.sin(a) * 9.5, center, 5.8 - Math.cos(a) * 9.5)
      dummy.rotation.y = -a + hinge
      dummy.scale.y = height
      dummy.updateMatrix()
      fins.setMatrixAt(j, dummy.matrix)
      dummy.position.y = -center
      dummy.updateMatrix()
      fins.setMatrixAt(j + count, dummy.matrix)
      dummy.position.y = 0
      dummy.scale.y = 2 * center - height + 0.14
      dummy.updateMatrix()
      links.setMatrixAt(j, dummy.matrix)
      dummy.position.y = center + height / 2 + 3.75
      dummy.scale.y = 7.56
      dummy.updateMatrix()
      links.setMatrixAt(j + count, dummy.matrix)
    }
    links.instanceMatrix.needsUpdate = fins.instanceMatrix.needsUpdate = true
    camera.fov = 53 + 6 * Math.sin(t * 0.18) - 4 * f.lift
    camera.position.set(Math.sin(t * 0.245) * 4.48, 1.69 + 0.59 * Math.cos(0.37 * t), 5.72 + 1.07 * Math.sin(0.29 * t))
    camera.lookAt(Math.sin(t * 0.36) * 1.83, 2.54 + 0.36 * Math.sin(0.31 * t), -3.1)
    camera.rotateZ(0.051 * Math.sin(0.4 * t) + 0.07 * f.swipe + 0.19 * f.spin)
  }
  return { scene, update }
}
