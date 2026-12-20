import CoreGraphics
import Foundation

/// Pen score for the 25 fps single. Source-space marks stay attached to the
/// architecture and horizon. The album break has no corresponding picture.
struct TunakInk {
    private enum Shot {case domes,orbit,hearth,water,shower,portico,torch}
    private let shot:Shot,seconds:Double,age:Double,opacity:Double

    init?(at time:Double) {
        guard time>=2.706,time<173 || (216.4..<300.48).contains(time) else{return nil}
        let source=DakitiFootage.tunakClock(time)
        let span:Range<Double>
        switch source {
        case 8.6..<17.75:shot = .domes;span=8.6..<17.75
        case 18.1..<22.85:shot = .orbit;span=18.1..<22.85
        case 26.4..<32.76:shot = .hearth;span=26.4..<32.76
        case 32.76..<36.56:shot = .water;span=32.76..<36.56
        case 39.64..<42.76:shot = .shower;span=39.64..<42.76
        case 45.6..<47.4:shot = .portico;span=45.6..<47.4
        case 49.56..<51.08:shot = .torch;span=49.56..<51.08
        default:return nil
        }
        seconds=source
        age=source-span.lowerBound
        opacity=min(clamp(age*4.8),clamp((span.upperBound-source)*2.25))
    }

    func draw(_ pen:DakitiPen) {
        let g=pen.g
        g.saveGState()
        defer{g.restoreGState()}
        // Invert the film gate in tunak.metal. Curves below use coordinates
        // in the original 480 by 360 print including the cropped margins.
        let scale=720.0/(360*0.881)
        g.translateBy(x:640-240*scale,y:360-0.465*360*scale)
        g.scaleBy(x:scale,y:scale)
        g.setAlpha(opacity)
        func sketch(_ knots:[Double],_ progress:Double,_ width:Double=0.65,_ strength:Double=0.68) {
            guard progress>0 else{return}
            let points=stride(from:0,to:knots.count,by:2).map{CGPoint(x:knots[$0],y:knots[$0+1])}
            pen.line(points,progress,width,strength,0.71)
        }
        func thread(_ phase:Double,_ width:Double,_ light:Double,_ path:(Double)->CGPoint) {
            guard phase>0,light>0.01 else{return}
            pen.line((0...36).map{path(Double($0)/36)},phase,width,light)
        }
        switch shot {
        case .domes:
            sketch([-3,239,34,222,76,174,83,155,80,131,88,117,109,106,123,83,129,106,140,123,141,144,136,157,148,167],age*0.53)
            sketch([146,167,154,143,170,116,167,111,180,104,192,76,187,64,198,54,208,64,204,77,211,103,219,114,214,123,224,160],(age-1.55)*0.57,0.86)
            sketch([229,154,229,125,237,109,251,91,265,111,273,126,273,158,288,176,297,236,325,262],(age-3.08)*0.59)
            for j in 0..<3 {
                let f=Double(j)
                thread((age-4.3-f*0.28)*0.6,0.51,0.46) { u in
                    let a=3.61+u*2.54
                    return CGPoint(x:187+cos(a)*(147+f*9),y:168+sin(a)*(125+f*4))
                }
            }
        case .orbit:
            // The hot tip retreats into the planet. Trace the latitude it
            // crosses, leaving the globe and the sun in the original print.
            for j in 0..<3 {
                let f=Double(j)
                thread((age-0.27*f)*0.66,0.71-0.06*f,0.7-0.082*f) { u in
                    let a=3.34+u*3.74
                    let x=cos(a)*(220+f*8),y=sin(a)*(31+f*8)
                    return CGPoint(x:161+x,y:211+y-0.14*x)
                }
            }
        case .hearth:
            for j in 0..<3 {
                let f=Double(j)
                thread((age-f*0.26)*0.89,0.88-f*0.15,0.81-f*0.11) { u in
                    let a=4.1+u*5.43
                    return CGPoint(x:327+cos(a)*(128+f*13),y:277+sin(a)*(33+f*5)+cos(a)*9)
                }
            }
            for j in 0..<15 {
                let f=Double(j),a=age-0.35-f*0.23
                guard a>0,a<1.64 else{continue}
                let dir=sin(45.82*f+1.64)
                thread(a,0.68,0.77*sin(a*1.91)) { u in
                    let x=321+dir*(73+46*u)+19*sin(4*u+f+0.3*a)
                    return CGPoint(x:x,y:273-38*a-(93+51*cos(f*34))*u)
                }
            }
        case .water:
            for j in 0..<6 {
                let f=Double(j),side=j%2==0 ? -1.0:1.0
                thread((age-f*0.145)*0.94,0.69,0.71-0.045*f) { u in
                    let x=237+side*(u*268+21)
                    let ripple=sin(u*23+seconds*2+f)*3+cos(u*13+f)*2
                    return CGPoint(x:x,y:256+0.086*(x-240)+ripple+f*5+age*5)
                }
            }
        case .shower:
            for j in 0..<46 {
                let f=Double(j),s=age*0.54-f*0.022
                guard s>0,s<1 else{continue}
                let x=232+sin(f*45)*s*201,y=257-(157+cos(f*8)*77)*sin(s*2.77)
                sketch([x,y,x+sin(f*45)*3,y-7*cos(s*2.77)],1,0.96,0.91*sin(s*Double.pi))
            }
        case .portico:
            for side in [-1.0,1.0] {
                g.saveGState()
                g.translateBy(x:238,y:0);g.scaleBy(x:side,y:1)
                sketch([0,43,20,48,57,54,75,62,88,76,115,77,111,81,106,84,0,84],age*1.45,0.84)
                sketch([0,94,72,94,110,93,99,103,97,111,97,145],(age-0.32)*1.44,0.73)
                g.restoreGState()
            }
        case .torch:
            // The second angle is cropped in past the roof. Draw the flame
            // between the two performers, then catch its reflection below.
            sketch([239,193,239,139,220,137,232,133,258,132,244,138,240,138],age*2,0.88)
            for d in -1...1 {
                let k=Double(d)
                thread((age-0.21-abs(k)*0.09)*2,0.75,0.82){u in
                    let x=240+k*(13-10*u)+u*7*sin(6*u+seconds*5+k*0.3)
                    return CGPoint(x:x,y:131-u*(52-11*abs(k)))
                }
            }
        }
    }

    static func placed(_ title:DakitiLettering) -> DakitiLettering {
        // These opening shots have no face to register. Keep the lettering
        // beside the fire pit and above the illuminated water instead.
        guard let clock=title.anchor,(25.15..<39.35).contains(clock) else{return title}
        let water=clock>=34.4
        return DakitiLettering(words:title.words,split:title.split,x:water ? 349:338,
            y:water ? 419:513,width:min(title.width,481),angle:-0.093,
            fade:title.fade,anchor:clock)
    }

    // A broad, slanted nib for the Roman reading. The stems have a low
    // shoulder and the t's long cross-stroke leads into the next letter.
    private static let hand:[Character:PenGlyph]=[
        "t":.init(15,"-2 7 5 12 9 25 8 28 6 22 4 9 4 2 8 0 16 5/-3 16 5 17 13 18 20 18"),
        "u":.init(18,"0 6 3 12 4 16 2 5 3 1 7 1 12 8 15 16 13 5 14 1 19 5"),
        "n":.init(20,"-1 4 4 13 4 16 3 2 9 12 14 16 16 13 14 4 16 1 21 5"),
        "a":.init(18,"14 12 11 16 5 14 1 6 3 1 8 2 14 12 15 16 13 5 14 1 19 5"),
        "k":.init(18,"0 5 6 15 10 27 9 30 6 26 3 15 2 0/3 6 10 14 14 16 15 13 11 9 6 8 10 6 15 -1 20 0 23 3")
    ]
    static func write(_ title:DakitiLettering,on pen:DakitiPen,time:Double) {
        let g=pen.g
        g.saveGState();defer{g.restoreGState()}
        g.translateBy(x:title.x,y:title.y)
        g.rotate(by:title.angle-0.016)
        g.setAlpha(title.fade)
        func writeRow(_ tokens:ArraySlice<DakitiLettering.Token>,y:Double) {
            let runs=tokens.map { $0.text.compactMap{hand[$0] ?? PenGlyph.pen($0)} }
            let length=runs.reduce(-14.0){$0+14+$1.reduce(0){$0+$1.advance}}
            let size=min(title.split>0 ? 2.43:3.06,title.width/max(length,1))
            g.saveGState();defer{g.restoreGState()}
            g.translateBy(x:0,y:y)
            g.scaleBy(x:size,y:-size*0.54)
            var x = -length*0.5
            for (token,glyphs) in zip(tokens,runs) {
                for (index,glyph) in glyphs.enumerated() {
                    let f=token.progress*Double(glyphs.count)-Double(index)
                    guard f>0 else{return}
                    let slant=0.146+sin(x*0.81)*0.045
                    let lift=1.39*sin(x*0.046)+0.38*cos(x*0.3)
                    for (j,part) in glyph.paths.enumerated() {
                        let points=part.map {p in CGPoint(x:x+p.x+slant*p.y,y:(p.y+lift)/0.54)}
                        let phase=glyph.paths.count==1 ? f:(j==0 ? f*1.26:(f-0.76)*4.17)
                        pen.line(points,phase,max(2.38/size,2.01+0.18*cos(x)),0.98)
                    }
                    x+=glyph.advance
                }
                x+=14
            }
            // A fine string resonates briefly after each sung reply.
            guard let release=tokens.last?.progress,release>0.45 else{return}
            let t=time-(title.anchor ?? time)
            let tail=min(72,length*0.42)
            let sweep=(0...22).map { i -> CGPoint in
                let u=Double(i)/22
                let wave=sin(5.4*u-7*t)*sin(.pi*u)*1.32
                return CGPoint(x:length*0.5-tail*(1-u)+6,y:(-7+wave-3*sin(.pi*u))/0.54)
            }
            pen.line(sweep,(release-0.45)*1.85,1.07,0.71)
        }
        let cut=title.split
        if cut>0 {writeRow(title.words[..<cut],y:-26)}
        writeRow(title.words[cut...],y:cut==0 ? 17:59)
    }
}
