import AppKit

/// Each control is a continuous 0...1 signal in source time. The maps are
/// already in memory, so the graphics thread never opens PCM or calls the rack.
struct StagePrintLevels {
    let bass, drum, voice, air: Double
}

#if !WALL_CHECK && !STAGE_CHECK
extension StagePrintLevels {
    init(rhythm: Deck, at time: Double, singer: Deck?, vocalTime: Double, frame: VJFrame, hit: Double) {
        let mask = rhythm.stems.values
        var bass = frame.low, drum = hit, treble = frame.high
        if let map = rhythm.track.bassMap {
            // Smooth at the measured rate, independent of dropped video frames.
            // A short asymmetric tail lets a transient land on the attack.
            var levels = SIMD3<Double>.zero
            for n in 0..<5 {
                let p = map.sample(max(0, time - Double(n)*map.hop))
                levels += SIMD3(p.bass, p.kick, p.hats) * (Double(5-n)/15)
            }
            bass = levels.x
            drum = levels.y
            treble = levels.z
        }
        var vocal = 0.0
        if let singer {
            vocal = frame.mid
            if let stem = singer.track.stem, !stem.activity.isEmpty {
                let x = clamp(vocalTime/stem.hop, 0, Double(stem.activity.count-1))
                let i = Int(x)
                let start = stem.activity[i]
                vocal = start + (stem.activity[min(i+1,stem.activity.count-1)]-start)*(x-Double(i))
            }
            vocal *= singer.stems.values[0]
        }
        self.init(bass:clamp(bass*mask[2]), drum:clamp(drum*mask[1]),
                  voice:clamp(vocal), air:clamp(treble*mask[1]))
    }
}
#endif

private enum PrintInk {
    static let rgb = CGColorSpaceCreateDeviceRGB()
    static func ramp(_ values:[Int], _ alpha:[CGFloat] = [])->CGGradient {
        let stops = values.enumerated().map { i,value in
            color(value).cgColor.copy(alpha: alpha.isEmpty ? 1:alpha[i])!
        }
        return CGGradient(colorsSpace:rgb, colors:stops as CFArray,locations:nil)!
    }
    static let sea = ramp([0x005557,0x002a36,0x021621,0x010712])
    static let bell = ramp([0xb9ffcf,0x17dbc3,0x0089ac,0x0076a2],[0.94,0.51,0.29,0])
    static let ice = color(0xadffdf).cgColor
    static let aqua = color(0x28dfcd).cgColor
    static let ember = color(0xff9453).cgColor
    static let dusk = ramp([0xffab50,0xf9572c,0xb42230,0x5e1440,0x210d32])
    static let horizon = color(0xffad53).cgColor
    static let night = color(0x100f25).cgColor
    static let woven = [0x130e28,0x201846,0x2b2165,0x3b2b84,0x5136a4,0x6644c5,0x825ee4,0x9777ff,
                        0x5a2c42,0x863d52,0xb0515c,0xd56b63,0xf68e79,0xffb996,0xffdab0,0xffedcf].map{color($0).cgColor}
    static let skyline = [0xb73835,0x77203c,0x3c1837,0x1b1531].map {color($0).cgColor}
}

extension VJFrame {
    func prints(_ id:Int, _ beat:Double, _ hit:Double, parts:StagePrintLevels?=nil) {
        let input = parts ?? StagePrintLevels(bass:low,drum:hit,voice:mid,air:high)
        g.saveGState()
        defer { g.restoreGState() }
        g.setBlendMode(.normal)
        switch id {
        case 22: pelagic(beat,input)
        case 23: switchyard(beat,input)
        case 24: biasCut(beat,input)
        default: break
        }
    }

    private func pelagic(_ beat:Double, _ power:StagePrintLevels) {
        let drift = t*0.28+beat*0.115
        g.drawRadialGradient(PrintInk.sea,startCenter:CGPoint(x:0,y:235),startRadius:0,
                             endCenter:CGPoint(x:0,y:235),endRadius:width*0.62,options:.drawsAfterEndLocation)
        g.setBlendMode(.plusLighter)
        g.setLineJoin(.bevel)
        g.setFillColor(PrintInk.aqua)
        for k in 0..<3 {
            g.setAlpha(0.21+0.09*Double(k)+power.air*0.12)
            g.beginPath()
            for n in 0..<93 {
                let q=Double(k*93+n)
                let y=(q*0.754877666 + drift*(0.019+0.009*Double(k))).truncatingRemainder(dividingBy:1)
                let x=(q*0.324717957).truncatingRemainder(dividingBy:1)
                let s=0.7+0.41*Double(k)
                g.addRect(CGRect(x:width*(x-0.5)+7*cos(q+drift),y:height*(y-0.5),width:s,height:s))
            }
            g.fillPath()
        }
        func animal(_ x:Double,_ y:Double,_ size:Double,_ roll:Double,_ depth:Double) {
            g.saveGState()
            defer {g.restoreGState()}
            g.translateBy(x:x,y:y);g.rotate(by:roll);g.scaleBy(x:size,y:size)
            let phase=drift+depth*4
            let contract=0.5+0.5*cos(beat*pi/2+phase)
            let radius=223-19*contract-17*power.drum+23*power.bass
            let rise=131+25*contract+19*power.voice
            let flow=phase*1.9
            // Pulses propagate down each filament from the bell, rather than
            // translating the entire contour rigidly on each transient.
            let filaments = depth>0.75 ? 24:13
            for n in 0..<filaments {
                let u=Double(n)/Double(filaments-1)*2-1
                let length=255+139*cos(u*1.41)+73*sin(Double(n)*6.71)
                let main=n%5==2
                g.setStrokeColor(main ? PrintInk.ember:PrintInk.aqua)
                g.setAlpha(depth*(main ? 0.88:0.35+0.16*cos(u*17)))
                g.setLineWidth(main ? 2.4+power.air:1.12)
                g.beginPath()
                for j in 0...44 {
                    let z=Double(j)/44
                    let bend=sin(z*6.8-flow+u*3)+0.28*cos(z*13+phase+u*9)
                    let lace=sin(z*25+Double(n)*0.48-flow*1.7)
                    let sx=radius*u*(0.87-0.51*z)+bend*z*73+lace*z*(9+11*power.voice)
                    let sy=35-length*z+z*6*lace
                    let point=CGPoint(x:sx,y:sy)
                    if j==0 {g.move(to:point)} else {g.addLine(to:point)}
                }
                g.strokePath()
            }
            g.saveGState()
            g.scaleBy(x:1,y:0.56)
            g.setAlpha(depth*(0.76+0.21*power.voice))
            g.drawRadialGradient(PrintInk.bell,startCenter:.zero,startRadius:0,
                                 endCenter:.zero,endRadius:radius*1.33,options:[])
            g.restoreGState()
            // A foreshortened dome. Intersect radial ribs with latitudes
            // on the same rippled surface, preserving their junctions.
            let spin=phase*0.31
            func point(_ a:Double,_ q:Double)->CGPoint {
                let scallop=cos(12*a+spin*3)
                let r=radius*sin(q*1.83)*(1+0.054*q*scallop)
                let crown=rise*cos(q*1.66)
                let edge=16*scallop*q*q+9*sin(4*a-flow)
                return CGPoint(x:r*cos(a),y:0.24*r*sin(a)+crown+edge)
            }
            let latitudes=depth>0.75 ? 16:10
            let segments=depth>0.75 ? 96:72
            for row in 1...latitudes {
                let q=Double(row)/Double(latitudes)
                g.setAlpha(depth*(row==latitudes ? 0.9:row%4==0 ? 0.52:0.23))
                g.setStrokeColor(row==latitudes ? PrintInk.ice:PrintInk.aqua)
                g.setLineWidth(row==latitudes ? 2.45:0.92)
                g.beginPath()
                g.move(to:point(0,q))
                for j in 1...segments {g.addLine(to:point(Double(j)*2*pi/Double(segments),q))}
                g.strokePath()
            }
            let ribs=depth>0.75 ? 48:24
            for n in 0..<ribs {
                let a=Double(n)*2*pi/Double(ribs)+spin
                g.setStrokeColor(n%4==0 ? PrintInk.ice:PrintInk.aqua)
                g.setLineWidth(n%4==0 ? 2.1:0.88)
                g.setAlpha(depth*(0.6-0.25*sin(a)))
                g.beginPath()
                g.move(to:point(a,0))
                for j in 1...16 {g.addLine(to:point(a,Double(j)/16))}
                g.strokePath()
            }
            g.setFillColor(PrintInk.ember);g.setAlpha(depth)
            for n in 0..<72 {
                let p=point(Double(n)*pi/36,0.98)
                let r=n%6==0 ? 3.7+power.air*2.8:1.55
                g.fillEllipse(in:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r))
            }
        }
        animal(-width*0.36+50*sin(drift),-35+90*cos(0.6*drift),0.55,-0.56,0.57)
        animal(width*0.32,115+82*sin(0.7*drift),0.43,0.41,0.49)
        animal(60*sin(drift*0.83),80+57*cos(drift)+12*power.drum,1.14,-0.19+0.31*sin(drift*0.47),0.98)
    }

    private func switchyard(_ beat:Double,_ power:StagePrintLevels) {
        let horizon = -height*0.24
        let travel = beat*0.39+t*0.085
        let sunlight = PrintInk.horizon
        let dark = PrintInk.night
        g.drawLinearGradient(PrintInk.dusk,start:CGPoint(x:0,y:horizon),end:CGPoint(x:0,y:height*0.54),
                             options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        let xSun = 0.14*width*cos(beat*0.062+0.5)
        let ySun = height*(0.11+0.04*sin(t*0.23))
        let radius = 134+18*power.bass+14*power.voice
        g.setFillColor(color(0xffec9a).cgColor)
        g.fillEllipse(in:CGRect(x:xSun-radius,y:ySun-radius,width:2*radius,height:2*radius))
        // Contrails and distant air traffic, set in world coordinates.
        for i in 1...20 {
            let h=Double(i)*0.61803398875
            let x=(h+0.009*travel).truncatingRemainder(dividingBy:1)
            g.setFillColor(i%4==0 ? sunlight:PrintInk.skyline[0])
            g.setAlpha(i%4==0 ? 0.68:0.34)
            let y=height*(0.12+0.28*cos(h*15))
            g.fill(CGRect(x:x*width*1.6-width*0.8-136,y:y,width:132+105*sin(h),height:1+Double(i%4)))
        }
        g.setAlpha(1)
        // Sparse window masks travel with their building, and open along
        // a wavefront once per measure. No random re-seeding between frames.
        func noise(_ i:Int)->Double {
            var x=UInt32(truncatingIfNeeded:i)
            x=(x ^ (x >> 16)) &* 0x7feb352d
            x=(x ^ (x >> 15)) &* 0x846ca68b
            return Double(x ^ (x >> 16))/Double(UInt32.max)
        }
        let reach=width/2+60
        for layer in 0..<4 {
            let z=Double(layer)
            let pitch=28+z*21
            let scroll=travel*(8+10*z+7*z*z)
            let ground=horizon-44-z*46
            let ink=PrintInk.skyline[layer]
            g.setFillColor(ink)
            g.fill(CGRect(x:-reach,y:-height/2,width:2*reach,height:height/2+ground+4))
            let windows=CGMutablePath()
            let beacons=CGMutablePath()
            let first=Int(floor((scroll-reach)/pitch)),last=Int(ceil((scroll+reach)/pitch))
            for i in first...last {
                let id=(i+820)*51+layer
                let x=Double(i)*pitch-scroll
                let w=pitch*(0.68+0.51*noise(id+3))
                let floors=4+Int(noise(id)*19)
                let stories=10+z*1.4
                let roof=ground+Double(floors)*stories+(layer==1 ? 142*noise(id+1):42)
                g.fill(CGRect(x:x,y:ground,width:w,height:roof-ground))
                let setback=w*0.14
                g.fill(CGRect(x:x+setback,y:roof-1,width:w*(0.21+noise(id+2)*0.55),height:5+9*noise(id+4)))
                if noise(id+9)>0.64 {
                    let mast=22+53*noise(id+23)
                    g.fill(CGRect(x:x+w*0.24,y:roof,width:2,height:mast))
                    beacons.addRect(CGRect(x:x+w*0.24-1,y:roof+mast,width:4,height:3))
                }
                if layer>0 {
                    let sweep=cos((x/width)*5+t*0.5)
                    for row in 1..<floors {
                        let lit=noise(id+row+65)
                        guard lit>0.36 else{continue}
                        let y=roof-Double(row)*stories
                        let start=x+setback
                        if row%5==0 && sweep>0 {
                            windows.addRect(CGRect(x:start,y:y,width:w*0.70,height:2))
                        } else {
                            for col in 0..<5 where noise(id+row*19+col)>0.56 {
                                windows.addRect(CGRect(x:start+Double(col)*w*0.14,y:y,width:3+z,height:2+z))
                            }
                        }
                    }
                }
            }
            g.setAlpha(0.22+0.28*power.voice+0.10*z)
            g.setFillColor(sunlight);g.addPath(windows);g.fillPath()
            g.setAlpha(0.51+0.44*power.air)
            g.setFillColor(color(0xff593b).cgColor);g.addPath(beacons);g.fillPath()
            g.setAlpha(1)
        }
        // Elevated electric railway, catenaries and paired slab gantries.
        let rail = -height*0.309+8*power.drum
        let spacing=width*0.64
        let offset=(travel*141).truncatingRemainder(dividingBy:spacing)
        g.setStrokeColor(dark);g.setFillColor(dark)
        for i in -2...2 {
            let x=Double(i)*spacing-offset
            g.fill(CGRect(x:x,y:rail-35,width:16,height:height*0.71))
            g.fill(CGRect(x:x+20,y:rail-35,width:5,height:height*0.71))
            let cap=rail+height*0.64
            g.fill(CGRect(x:x-38,y:cap,width:98,height:8))
            g.setLineWidth(2.2)
            for k in 0...2 {
                let h=cap-Double(k)*19
                g.move(to:CGPoint(x:x,y:h))
                g.addQuadCurve(to:CGPoint(x:x+spacing,y:h),control:CGPoint(x:x+spacing*0.51,y:h-75-Double(k)*14))
            }
            g.strokePath()
            g.setLineWidth(7)
            g.move(to:CGPoint(x:x,y:cap-46));g.addLine(to:CGPoint(x:x+52,y:cap));g.strokePath()
        }
        g.fill(CGRect(x:-reach,y:rail-12,width:2*reach,height:23))
        g.fill(CGRect(x:-reach,y:rail-32,width:2*reach,height:8))
        for i in -3...3 {
            let x=Double(i)*364+(travel*106).truncatingRemainder(dividingBy:364)
            let car=CGRect(x:x,y:rail+8,width:357,height:68)
            g.setFillColor(dark);g.addPath(CGPath(roundedRect:car,cornerWidth:13,cornerHeight:13,transform:nil));g.fillPath()
            g.fill(CGRect(x:x+47,y:rail+73,width:115,height:7))
            g.setFillColor(PrintInk.skyline[0]);g.fill(CGRect(x:x,y:rail+21,width:357,height:4))
            g.setFillColor(sunlight)
            g.setAlpha(0.18)
            g.fill(CGRect(x:x+12,y:rail+39,width:332,height:21))
            for pane in 0..<8 {
                let a=Double(pane)
                g.setAlpha(0.38+0.23*power.voice+0.11*sin(t+a*0.61))
                g.fill(CGRect(x:x+13+a*42,y:rail+39,width:37,height:21))
            }
            g.setAlpha(1)
        }
        // A restrained horizontal glint at the bass pickup.
        g.setFillColor(sunlight);g.setAlpha(0.4+power.drum*0.5)
        g.fill(CGRect(x:xSun-265,y:rail-18,width:530,height:1.5))
    }

    private func biasCut(_ beat:Double,_ power:StagePrintLevels) {
        // Draw the two surfaces of a continuous folded check fabric. Every
        // warp and weft shares sampled vertices, even when the cloth curls.
        let black=color(0x100c21).cgColor
        g.setFillColor(black)
        g.fill(CGRect(x:-width/2,y:-height/2,width:width,height:height))
        g.rotate(by:0.32+0.12*sin(t*0.23))
        let phase=t*0.19+beat*0.13
        let cols=38,rows=19
        let pitch=height*0.073
        let lift=68+21*power.bass+8*power.drum
        let span=width*0.69+height*0.31
        let selvage=color(0xffb761).cgColor
        let light=color(0xff8bae).cgColor
        var last=[CGPoint](repeating:.zero,count:cols+1)
        var row=last
        var facets=[CGMutablePath]()
        for _ in 0..<PrintInk.woven.count {facets.append(CGMutablePath())}
        for j in 0...rows {
            let v=Double(j)/Double(rows)-0.5
            let z=2*pi*v
            let y=v*pitch*Double(rows)
            let liftY=sin(phase+z*1.3)
            for i in 0...cols {
                let u=Double(i)/Double(cols)-0.5
                let a=2*pi*u
                let bend=cos(a*1.7+phase+z*0.29)
                let ripple=sin(phase*1.18-z*1.38+a*1.59)
                let skew=sin(z*1.25+phase*0.49)
                let x=u*span*2+skew*110+liftY*40*bend
                let yy=y+lift*bend+52*ripple+power.voice*20*sin(a+phase-z)
                row[i]=CGPoint(x:x,y:yy)
                guard i>0 && j>0 else {continue}
                let shade=clamp(0.52+0.29*skew-0.18*ripple+0.10*bend)
                let tone=Int(shade*7)
                let stripe=(j+i)%2==0
                let lane=facets[tone+(stripe ? 8:0)]
                lane.move(to:last[i-1]);lane.addLine(to:last[i]);lane.addLine(to:row[i])
                lane.addLine(to:row[i-1]);lane.closeSubpath()
            }
            swap(&last,&row)
        }
        for (i,path) in facets.enumerated() {
            let ink=PrintInk.woven[i]
            g.setFillColor(ink);g.setStrokeColor(ink)
            g.setLineWidth(0.65);g.addPath(path);g.drawPath(using:.fillStroke)
        }
        g.setLineCap(.round)
        for k in [-1.0,1.0] {
            let ribbon=CGMutablePath()
            for n in 0...132 {
                let u=Double(n)/132-0.5
                let x=u*span*2
                let y=k*(196+12*power.voice)+80*cos(u*9+phase+0.74*k)+22*sin(phase+u*17)
                let p=CGPoint(x:x,y:y)
                if n==0 {ribbon.move(to:p)} else {ribbon.addLine(to:p)}
            }
            for (w,c) in [(23.0,black),(16.0,k<0 ? selvage:light),(3.0,black)] {
                g.setStrokeColor(c);g.setLineWidth(w+power.air*2);g.addPath(ribbon);g.strokePath()
            }
        }
    }
}
