import CoreGraphics
import CoreText
import Foundation
import Metal

// Recording-specific cues, in audio time. All marks are deterministic on
// seek, pause, reverse jog or repeat. Nothing accumulates across frames.
struct DakitiLettering:Equatable {
    struct Token:Equatable {let text:String,progress:Double}
    let words:[Token],split:Int,x:Double,y:Double,width:Double,angle:Double,fade:Double
    var anchor:Double?=nil
    var canWriteByHand:Bool {words.allSatisfy { $0.text.allSatisfy { PenGlyph.pen($0) != nil } }}
    static func cue(_ lines:[Caption],at time:Double,look:inout StageFilm.Look) {
        var lo=0,hi=lines.count
        while lo<hi {
            let mid=(lo+hi)/2
            if lines[mid].start<=time+0.12 {lo=mid+1}else{hi=mid}
        }
        guard lo>0 else{return}
        // The DJ waveform wraps after seven words. Join those fragments
        // before splitting the projected call and response at punctuation.
        var index=lo-1
        if let id=lines[index].words.first?.line {
            while index>0 && lines[index-1].words.last?.line==id {index-=1}
            while lo<lines.count && lines[lo].words.first?.line==id {lo+=1}
        }
        var words=lines[index..<lo].flatMap(\.words)
        let last=lines[lo-1].end
        var end=min(last+0.32,lo<lines.count ? lines[lo].start-0.12:last+0.32)
        func comma(_ w:Word)->Bool {w.word.hasSuffix(",")}
        if words.count>7,last-lines[index].start>3.25 {
            let n=words.count
            let cut=words.indices.first{ $0>=2 && $0<n-3 && comma(words[$0]) }.map{$0+1} ?? n/2
            if time<words[cut].start-0.12 {
                end=words[cut].start-0.12
                words=Array(words.prefix(cut))
            } else {words=Array(words.dropFirst(cut))}
        }
        guard let first=words.first,time<end else{return}
        let pivot=words.indices.first{ $0>=1 && $0<words.count-1 && comma(words[$0]) }
        let cut=pivot.map{$0+1} ?? (words.count>=5 ? (words.count+1)/2:0)
        // Positions in the 1280x720 edit. Keep each line anchored through
        // the close-ups. The paired replies sit on either side of the booth.
        let x:Double,y:Double,w:Double,angle:Double
        switch first.start {
        case 27..<29.5: (x,y,w,angle)=(218,335,340,-0.11)
        case 29.5..<31.5: (x,y,w,angle)=(1050,341,307,-0.09)
        case 31.5..<34: (x,y,w,angle)=(525,188,412,-0.12)
        case 34..<36: (x,y,w,angle)=(317,485,448,-0.13)
        case 36..<39: (x,y,w,angle)=(628,553,610,-0.064)
        case 39..<41: (x,y,w,angle)=(319,503,458,-0.12)
        case 41..<43: (x,y,w,angle)=(889,555,505,-0.08)
        case 43..<45: (x,y,w,angle)=(371,534,487,-0.12)
        case 45..<47.8: (x,y,w,angle)=(833,530,518,-0.09)
        case 47.8..<50.1: (x,y,w,angle)=(604,533,586,-0.08)
        case 50.1..<52.5: (x,y,w,angle)=(629,429,594,-0.14)
        default: (x,y,w,angle)=(640,536,598,-0.062)
        }
        let tokens=words.map { word -> Token in
            let length=min(0.52,max(0.08,word.end-word.start))
            let finish=min(word.start+length*0.45,end-0.34)
            let start=min(finish-0.14,word.start-0.12)
            return Token(text:word.word.lowercased(),progress:clamp((time-start)/(finish-start)))
        }
        look.lettering=Self(words:tokens,split:cut,x:x,y:y,width:w,angle:angle,fade:clamp((end-time)/0.16))
    }
}

// Original single-stroke lowercase alphabet. The baseline is zero, ascenders
// rise to 29, descenders fall to -12. Separate paths are actual pen lifts.
struct PenGlyph {
    let advance:Double,paths:[[CGPoint]]
    init(_ width:Double,_ data:String) {
        advance=width
        paths=data.split(separator:"/").map { stroke in
            let a=stroke.split(separator:" ").compactMap{Double($0)}
            return stride(from:0,to:a.count-1,by:2).map{CGPoint(x:a[$0],y:a[$0+1])}
        }
    }
    static let alphabet:[Character:PenGlyph]=[
        "a":.init(17,"13 11 11 15 6 14 2 9 1 3 4 0 9 3 14 15 13 6 14 1 18 3"),
        "b":.init(16,"0 4 5 17 8 27 6 30 3 26 1 15 1 1 5 11 10 15 14 12 13 6 9 1 4 1 6 4 13 4 17 7"),
        "c":.init(14,"11 11 11 15 6 14 2 10 1 4 4 0 10 1 15 5"),
        "d":.init(17,"13 10 10 15 5 14 1 7 2 1 7 1 13 11 16 30 14 23 12 5 14 0 18 4"),
        "e":.init(14,"0 6 6 7 11 11 10 15 5 14 1 7 2 2 7 0 14 4"),
        "f":.init(13,"0 6 6 16 10 27 9 30 5 27 3 16 4 -8 7 -11 9 -7 5 4 8 6 14 7/0 14 13 16"),
        "g":.init(17,"13 11 9 15 5 13 1 6 2 1 7 1 13 13 14 15 13 5 12 -7 7 -13 2 -11 6 -5 17 4"),
        "h":.init(17,"0 5 6 20 8 28 6 30 3 26 1 16 1 0 5 10 10 15 13 14 12 4 14 1 18 4"),
        "i":.init(8,"0 6 4 15 3 7 4 1 8 4/4 22 5 24"),
        "j":.init(9,"0 7 6 15 6 4 5 -7 1 -12 -4 -11 -2 -6 10 4/6 22 7 24"),
        "k":.init(17,"0 5 5 18 7 28 5 30 2 24 1 0/2 6 9 14 13 15 12 11 5 7 9 6 13 1 18 4"),
        "l":.init(9,"0 5 6 19 7 27 5 30 2 26 0 15 1 4 4 0 10 4"),
        "m":.init(26,"0 6 3 15 2 1 6 11 11 15 12 12 11 1 16 12 21 15 22 12 21 3 23 1 27 4"),
        "n":.init(17,"0 6 3 15 2 1 6 11 11 15 14 13 13 4 15 1 18 4"),
        "o":.init(16,"12 13 8 15 3 12 1 6 3 1 8 0 13 6 13 12 9 14 8 11 12 8 17 9"),
        "p":.init(16,"0 5 3 15 3 8 2 -12 3 4 7 13 12 15 15 10 12 3 7 1 4 3 8 4 17 6"),
        "q":.init(17,"13 10 10 15 4 13 1 6 2 1 7 1 14 15 14 5 12 -11 16 -5 19 -3"),
        "r":.init(13,"0 5 5 14 4 17 2 13 6 11 11 13 9 6 10 1 14 4"),
        "s":.init(14,"0 5 8 15 10 17 8 12 12 5 10 1 4 0 2 3 7 2 15 5"),
        "t":.init(11,"0 5 6 18 7 25 5 14 4 4 6 0 12 4/-2 14 14 16"),
        "u":.init(17,"0 6 3 15 2 6 4 1 9 3 14 15 13 5 14 1 18 4"),
        "v":.init(16,"0 7 2 15 4 11 6 1 10 4 14 14 13 16 12 11 17 9"),
        "w":.init(24,"0 6 3 15 2 5 5 1 10 6 12 14 12 5 15 1 20 6 22 15 20 15 21 10 25 9"),
        "x":.init(15,"0 11 4 15 8 9 11 1 16 4/13 15 0 0"),
        "y":.init(17,"0 6 3 15 2 5 4 1 10 4 14 15 13 1 11 -8 6 -13 1 -11 4 -6 18 4"),
        "z":.init(15,"0 11 6 15 12 14 5 6 11 7 13 1 10 -8 5 -12 3 -10 8 -4 17 4"),
        "0":.init(18,"10 24 5 22 2 14 2 5 5 1 10 2 14 11 14 21 11 25 7 24"),
        "1":.init(12,"0 17 5 21 8 25 7 12 6 1/1 0 11 1"),
        "2":.init(17,"0 18 3 24 10 25 13 20 9 11 1 1 8 2 16 1"),
        "3":.init(17,"0 20 5 25 11 24 13 20 11 16 5 13 12 13 15 9 13 3 7 0 1 2 0 5"),
        "4":.init(17,"7 25 1 10 15 11/12 21 11 0"),
        "5":.init(17,"14 25 4 24 2 14 8 16 13 14 14 7 10 1 4 0 0 4"),
        "6":.init(17,"13 25 9 24 4 18 1 9 2 3 6 0 12 2 14 8 12 13 7 14 2 10"),
        "7":.init(16,"0 23 7 25 15 25 9 14 5 0/3 12 13 13"),
        "8":.init(18,"10 24 5 24 2 20 4 15 12 10 15 5 11 1 5 0 1 4 2 9 12 16 14 21 10 25 7 25"),
        "9":.init(17,"14 20 11 25 5 24 2 19 3 13 8 11 13 15 14 22 14 13 12 5 7 0 3 1"),
        "(": .init(9,"7 26 2 18 1 6 6 -6"),
        ")": .init(9,"1 26 7 17 7 7 1 -6"),
        "'":.init(5,"1 16 3 22"), ",":.init(5,"2 2 1 -3"), ".":.init(5,"2 1 2 2"),
        "?":.init(14,"0 19 4 25 11 24 13 19 7 12 6 8/6 2 6 1"),
        "¿":.init(14,"8 15 8 14/7 9 5 5 0 0 1 -7 7 -9 12 -4"),
        "!":.init(7,"4 26 3 8/3 2 3 1"), "¡":.init(7,"3 15 3 14/3 9 2 -9"),
        "-":.init(12,"1 8 10 9"),"—":.init(22,"1 8 12 9 20 9"),
        "\"":.init(10,"1 17 3 23/6 17 8 23"),
        ":":.init(6,"2 14 2 13/2 2 2 1"),";":.init(6,"2 14 2 13/3 2 1 -3"),
        "…":.init(16,"2 1 2 2/7 1 7 2/12 1 12 2"),
        "/":.init(13,"0 -3 12 25"),
        "&":.init(21,"19 0 11 7 4 17 4 22 8 25 12 23 12 18 3 10 1 6 3 1 9 0 15 5 19 14"),
        " ":.init(11,"")
    ]
    // Cache accent strokes once. Dropping a dot on an accented i or
    // adding an acute to every unfamiliar letter changes the spelling.
    private static let marks:[Character:PenGlyph]={
        var result=[Character:PenGlyph]()
        for (letters,stroke) in [("áéíóúý","6 21 12 27"),("àèìòù","5 27 11 21"),
                                  ("ãñõ","2 21 6 24 12 21 15 24"),("âêîôû","2 21 8 26 13 21"),
                                  ("äëïöü","4 21 4 23/12 21 12 23"),("ç","7 0 10 -4 6 -7 3 -6")] {
            for letter in letters {
                guard let base=String(letter).decomposedStringWithCanonicalMapping.unicodeScalars.first,
                      let glyph=alphabet[Character(base)] else{continue}
                let dotless=base=="i"
                let body=dotless ? Array(glyph.paths.prefix(1)):glyph.paths
                let mark=PenGlyph(0,stroke).paths.map { path in
                    path.map { CGPoint(x:dotless ? $0.x*0.62:$0.x,y:$0.y) }
                }
                result[letter]=PenGlyph(advance:glyph.advance,paths:body+mark)
            }
        }
        return result
    }()
    static func pen(_ c:Character)->PenGlyph? {
        if let g=alphabet[c]{return g}
        switch c {
        case "’","‘","ʼ":return alphabet["'"]
        case "“","”":return alphabet["\""]
        case "‐","‑","–":return alphabet["-"]
        case " "," ":return alphabet[" "]
        case "е":return alphabet["e"] // lookalike in the local timed source
        default:return marks[c]
        }
    }
    private init(advance:Double,paths:[[CGPoint]]){self.advance=advance;self.paths=paths}
}

// One reusable luminance plate, touched only by the serial film worker.
// The shader refracts its ink in the sea and lights the wet edge.
final class DakitiPen {
    let ink:MTLTexture
    let g:CGContext
    init?(_ device:MTLDevice) {
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r8Unorm,width:1280,height:720,mipmapped:false)
        d.storageMode = .shared
        guard let ink=device.makeTexture(descriptor:d),
              let g=CGContext(data:nil,width:1280,height:720,bitsPerComponent:8,bytesPerRow:1280,
               space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else{return nil}
        self.ink=ink;self.g=g
        g.translateBy(x:0,y:720)
        g.scaleBy(x:1,y:-1)
        g.setLineCap(.round)
        g.setLineJoin(.round)
    }

    // Interpolate a partial final segment so even a long pen stroke writes
    // continuously. The two controls preserve the tangent across each knot.
    func line(_ points:[CGPoint],_ phase:Double,_ weight:Double,_ light:Double,_ smooth:Double=1) {
        guard phase>0,light>0,points.count>1 else{return}
        let length=points.count-1
        let clock=min(1,phase)*Double(length)
        g.beginPath();g.move(to:points[0])
        for j in 0..<Int(ceil(clock)) {
            let p=points[max(0,j-1)],a=points[j],b=points[j+1],q=points[min(length,j+2)]
            let t=min(1,clock-Double(j)),r=1-t,k=smooth/6
            let c=CGPoint(x:a.x+k*(b.x-p.x),y:a.y+k*(b.y-p.y))
            let d=CGPoint(x:b.x-k*(q.x-a.x),y:b.y-k*(q.y-a.y))
            func lerp(_ a:CGPoint,_ b:CGPoint)->CGPoint{CGPoint(x:r*a.x+t*b.x,y:r*a.y+t*b.y)}
            let one=lerp(a,c),mid=lerp(c,d),two=lerp(one,mid)
            g.addCurve(to:lerp(two,lerp(mid,lerp(d,b))),control1:one,control2:two)
        }
        g.setLineWidth(weight)
        g.setStrokeColor(gray:light,alpha:1)
        g.strokePath()
    }

    private func text(_ title:DakitiLettering) {
        let split=title.split
        g.saveGState();defer{g.restoreGState()}
        g.translateBy(x:title.x,y:title.y);g.rotate(by:title.angle)
        g.setAlpha(title.fade)
        func row(_ tokens:ArraySlice<DakitiLettering.Token>,_ y:Double,_ limit:Double,_ shift:Double) {
            guard !tokens.isEmpty else{return}
            let runs=tokens.map{$0.text.compactMap(PenGlyph.pen)}
            let size=runs.reduce(0.0){$0+$1.reduce(0.0){$0+$1.advance}+12}-12
            let scale=min(limit,title.width/max(1,size))
            var x = -size*0.5
            g.saveGState();defer{g.restoreGState()}
            g.translateBy(x:shift,y:y);g.scaleBy(x:scale,y:-scale)
            for (token,run) in zip(tokens,runs) {
                for (j,glyph) in run.enumerated() {
                    let phase=token.progress*Double(run.count)-Double(j)
                    guard phase>0 else{return}
                    let seed=x+Double(j)*1.93
                    let h=1+0.064*sin(seed*4.2),slant=0.24+0.07*sin(seed)
                    let ripple=sin(x*0.08)*1.22+0.48*cos(x*1.31)
                    for (k,part) in glyph.paths.enumerated() {
                        let path=part.map {pt in CGPoint(x:x+pt.x+slant*pt.y,y:h*pt.y+ripple)}
                        let partTime=phase*(glyph.paths.count==1 ? 1:1.28)
                        let stroke=k==0 ? partTime:(phase-0.76)*4.2
                        let nib=max(2.2/scale,1.26+0.16*cos(seed))
                        line(path,stroke,nib,0.97)
                    }
                    x+=glyph.advance
                }
                x+=12
            }
        }
        if split>0 {row(title.words[..<split],-38,2.18,-title.width*0.056)}
        row(title.words[split...],split==0 ? 12:42,split==0 ? 3.32:3.04,split==0 ? 0:title.width*0.035)
    }

    func draw(_ look:StageFilm.Look)->MTLTexture? {
        let time=Double(look.air.z)
        guard time>0,(look.air.x<0.64),
              look.lettering != nil || (27...54.8).contains(time),let data=g.data else{return nil}
        g.setFillColor(gray:0,alpha:1);g.fill(CGRect(x:0,y:0,width:1280,height:720))
        g.saveGState()
        g.scaleBy(x:4,y:4)
        illustrations(time)
        g.restoreGState()
        if let title=look.lettering {
            if title.canWriteByHand {text(title)} else {brush(title)}
        }
        ink.replace(region:MTLRegionMake2D(0,0,1280,720),mipmapLevel:0,withBytes:data,bytesPerRow:1280)
        return ink
    }

    private func illustrations(_ time:Double) {
        func stroke(_ points:[Double],_ phase:Double,_ width:Double=0.46,_ opacity:Double=0.68,_ smooth:Double=1) {
            guard phase>0 else{return}
            line(stride(from:0,to:points.count-1,by:2).map{CGPoint(x:points[$0],y:points[$0+1])},phase,width,opacity,smooth)
        }
        func gleam(_ x:Double,_ y:Double,_ s:Double,_ age:Double) {
            guard age>0,age<1.28 else{return}
            let d=s*clamp(age*5)*clamp((1.28-age)*1.45)
            stroke([x-0.72*d,y+0.1*d,x-1,y-1,x+0.18*d,y-d,x+1,y-1,x+0.72*d,y-0.1*d,x+1,y+1,x-0.18*d,y+d,x-1,y+1,x-0.72*d,y+0.1*d],age*2.8,0.44,0.87,0.22)
        }
        let t=time-26.53409
        if (0.49..<4.82).contains(t) {
            // Tracked corners of the rotating glass room, half a second apart.
            let keys:[[Double]]=[
                [102,66,121,39,215,54,126,132],[102,65,126,38,217,54,127,135],
                [102,64,136,36,220,55,137,136],[102,62,148,34,223,56,150,137],
                [103,61,161,34,225,57,163,138],[102,58,172,33,226,59,174,139],
                [102,56,183,31,226,58,185,139],[101,52,192,29,223,57,194,139],
                [97,50,198,29,219,57,200,139],[94,48,203,30,215,57,205,140]]
            let pos=(t-0.49)*2+0.5,i=min(8,Int(pos)),f=min(1,pos-Double(i))
            let p=zip(keys[i],keys[i+1]).map{$0+($1-$0)*f}
            let a=p[0],b=p[1],x=p[2],y=p[3],r=p[4],s=p[5]
            g.setAlpha(clamp((4.82-t)*3))
            stroke([a,128,a-0.3,(128+b)*0.5,a,b,(a+x)*0.5,(y+b)*0.5-0.6,x,y,(x+r)*0.5,(y+s)*0.5,r,s,r+1,92,r+2,128],(t-0.54)/1.65,0.56,0.88,0.12)
            stroke([x,y,x+0.6,57,x+0.4,82,x+1.7,113,p[6],p[7]],(t-1.32)/0.62,0.41,0.65,0.4)
            stroke([a,128,a+18,131,p[6],p[7],r+2,128],(t-1.75)/0.72,0.66,0.85,0.12)
            gleam(x,y,9,t-1.31);gleam(r,s,6,t-2.04)
            for j in 0..<3 {
                let delay=t-1.94-0.52*Double(j)
                guard delay>0 else{continue}
                let dx=35+delay*41,h=5+delay*6
                var wake=[CGPoint]()
                for k in 0...52 {
                    let angle=Double(k)*0.074-0.36,z=Double(k)
                    wake.append(CGPoint(x:160+dx*cos(angle),y:132+h*sin(angle)+0.52*sin(3*z+delay)))
                }
                line(wake,delay*0.98,0.38,0.51*clamp(2.6-delay))
            }
        } else if (4.83..<8.02).contains(t) {
            let d=t-4.83
            g.setAlpha(clamp((8.02-t)*2))
            // An ink flight across the opening in the sky.
            for j in 0..<3 {
                let n=Double(j),q=d-0.32*n
                let x=150+q*31+10*n,y=43+10*n-9*sin(q*1.7)
                let wing=7*sin(5*q+n)
                stroke([x-14,y-wing,x-8,y-wing-1,x,y,x+6,y-wing-3,x+14,y-wing-6],q*2.9,0.51,0.81,0.45)
            }
        } else if (8.05..<10.11).contains(t) || (13.55..<14.84).contains(t) || (19.85..<20.54).contains(t) {
            let start=t<11 ? 8.05:(t<16 ? 13.55:19.85)
            let d=t-start
            let x=(t<11 ? 211.0:193.0)-9*d,y=t<11 ? 47.0:61.0
            for j in 0..<4 {
                let a=Double(j),r=12+a*6
                stroke([x-r+3,y-15-a,x-r-1,y-5,x-r,y+4,x-r+5,y+11+a],(d-a*0.105)*2.6,0.58,0.82*clamp(1.64-d+0.12*a))
            }
            gleam(x+57,y-25,9,d-0.26)
        } else if (12.30..<12.99).contains(t) {
            for side in [-1.0,1.0] {
                stroke([160+side*15,77,160+side*34,48,160+side*63,34,160+side*94,33,160+side*76,54,160+side*47,68,160+side*78,59,160+side*61,82,160+side*34,93],(t-12.3)*2.0,0.56,0.86,0.55)
            }
        } else if (16.7..<18.8).contains(t) {
            let d=t-16.7
            stroke([12,119,35,94,65,76,104,71,138,83,127,94,107,92,128,67,191,45,251,33,299,9],d/1.52,0.41,0.59)
            gleam(191,45,8,d-1.05);gleam(251,33,5,d-1.26)
        } else if (24.68..<28.25).contains(t) {
            // Spray expands out of the impact and lingers over the next deck.
            let clock=t-26.14
            g.setAlpha(clamp((28.25-t)*1.34))
            for j in 0..<19 {
                let n=Double(j),s=j%2==0 ? -1.0:1.0
                let d=clock+0.47-0.31*sin(n*1.71)
                let dx=25+114*abs(sin(n*12.8)),h=35+55*abs(sin(n*2.32))
                if d>0 {
                    let x=154+dx*s*d*0.72,y=117-h*d*(2-d)
                    stroke([x,y,x+dx*s*0.04,y-h*(1-d)*0.09,x+dx*s*0.07,y-h*(1-d)*0.15],d*4,0.63,0.79)
                    if j%4==0 {gleam(x,y,5,d-0.5)}
                }
            }
        }
    }
}

extension DakitiLettering {
    /// Keep the whole phrase on one mark. Compare the exposure at its
    /// opening and just ahead of it, so the type cannot chase a dancer.
    func placed(_ marks:[FilmFocus],aspect:Double) -> Self {
        let height=split==0 ? 103.0:185.0
        let inset=width*0.5+66
        let left=clamp(inset,302,619),right=1280-left
        let candidates=[(clamp(x,left,right),y),(left,556.0),(right,556.0),(640.0,592.0),
                        (left,177.0),(right,177.0)]
        var best=Double.infinity,point=candidates[0]
        for (i,c) in candidates.enumerated(){
            var cost=i==0 ? 0.0:(i<=3 ? 0.06:0.55)
            for focus in marks {
                for mark in [focus.first,focus.second] where mark.w>0.055 {
                    let h=max(45.0,Double(mark.z)*755.0)
                    let fx=640+(Double(mark.x)-0.5)*720*aspect
                    let fy=Double(mark.y)*720
                    let dx=max(0,abs(fx-c.0)-0.41*width)
                    let dy=max(0,abs(fy+h*0.15-c.1)-height*0.47)
                    let gap=hypot(dx,dy)/h
                    cost+=Double(mark.w)*max(0,1.4-gap)
                }
            }
            if cost<best {best=cost;point=c}
        }
        return Self(words:words,split:split,x:point.0,y:point.1,width:width,angle:angle,fade:fade,anchor:anchor)
    }

    // Use timed word boundaries throughout. Layout and line breaks are
    // anchored to the phrase so the words don't jump when the shot cuts.
    static func film(_ lines:[Caption], at t:Double, tunak:Bool, seed:Int) -> Self? {
        var lo=0,hi=lines.count
        while lo<hi {
            let i=(lo+hi)/2
            if lines[i].start<=t+0.095 {lo=i+1} else {hi=i}
        }
        guard lo>0 else{return nil}
        let row=lines[lo-1]
        let end=min(row.end+0.26,lo<lines.count ? lines[lo].start-0.095:row.end+0.26)
        guard t<end,!row.words.isEmpty else{return nil}
        let chant=tunak && row.words.contains{["tunak","tunaka","तुनक"].contains($0.token)}
        let tokens=row.words.enumerated().map{ i,w -> Token in
            let next=i+1<row.words.count ? row.words[i+1].start:end
            let seconds=clamp(min(next,w.end)-w.start,0.11,0.5)
            let start=min(end-0.18,w.start-0.095)
            let length=min(0.28,seconds*0.66)
            let raw=w.word.lowercased()
            let stripped=raw.trimmingCharacters(in:CharacterSet(charactersIn:"()[]{}"))
            let word=chant && w.token=="toon" ? "tun":(stripped.isEmpty ? raw:stripped)
            return Token(text:word,progress:clamp((t-start)/length))
        }
        let n=tokens.count,characters=tokens.reduce(0){$0+$1.text.count+1}
        var split=0
        if chant && n==6 {split=3}
        else if characters>20 || n>5 {
            var best=Int.max,run=0
            for i in 1..<n {
                run+=tokens[i-1].text.count+1
                let diff=abs(characters-2*run)
                if diff<best {best=diff;split=i}
            }
        }
        let dir=(lo+seed)%2==0 ? -1.0:1
        let x=640+dir*(chant ? 182:(split==0 && n<4 ? 165:45))
        return Self(words:tokens,split:split,x:x,y:split>0 ? 550:564,
                    width:chant ? 580:(split>0 ? 742:846),
                    angle:(tunak ? -0.046:-0.062)+dir*0.013,fade:clamp((end-t)/0.096),anchor:row.start)
    }
}

extension DakitiPen {
    // The single-stroke alphabet covers Latin lyrics. Draw whole shaped
    // runs for other scripts so no glyph or combining mark is lost.
    private static let typeface:CTFont = {
        let url=Bundle.main.url(forResource:"TiroDevanagariHindi-Italic",withExtension:"ttf",subdirectory:"Fonts")
        if let face=url.flatMap({CGDataProvider(url:$0 as CFURL)}).flatMap({CGFont($0)}) {
            return CTFontCreateWithGraphicsFont(face,76,nil,nil)
        }
        return CTFontCreateWithName("ITFDevanagari-Medium" as CFString,76,nil)
    }()

    private func brush(_ title:DakitiLettering) {
        let attrs=[NSAttributedString.Key(kCTFontAttributeName as String):Self.typeface as Any,
                   NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String):true as Any]
        func row(_ tokens:ArraySlice<DakitiLettering.Token>,_ y:CGFloat){
            guard !tokens.isEmpty else{return}
            let runs=tokens.map { token -> (CTLine,Double,Double) in
                let line=CTLineCreateWithAttributedString(NSAttributedString(string:token.text,attributes:attrs))
                return (line,CTLineGetTypographicBounds(line,nil,nil,nil),token.progress)
            }
            let width=runs.reduce(-16.0){$0+$1.1+16}
            let scale=min(1.14,title.width/max(1,width))
            g.saveGState();defer{g.restoreGState()}
            g.translateBy(x:0,y:y)
            g.scaleBy(x:scale,y:-scale)
            g.textMatrix = .identity
            g.setFillColor(gray:1,alpha:title.fade)
            var x = -width/2
            for (line,w,f) in runs {
                guard f>0 else{break}
                g.saveGState()
                if f<1 {
                    let right=x-16+(w+41)*f
                    g.beginPath();g.move(to:.init(x:x-22,y:-48))
                    g.addLine(to:.init(x:right-9,y:-48))
                    g.addLine(to:.init(x:right+11,y:103))
                    g.addLine(to:.init(x:x-22,y:103));g.closePath();g.clip()
                }
                g.textPosition=CGPoint(x:x,y:0)
                CTLineDraw(line,g)
                g.restoreGState()
                x+=w+16
            }
        }
        g.saveGState();defer{g.restoreGState()}
        g.translateBy(x:title.x,y:title.y)
        g.rotate(by:title.angle)
        if title.split>0 {row(title.words[..<title.split],-26)}
        row(title.words[title.split...],title.split>0 ? 62:18)
    }

    func project(_ look:StageFilm.Look,tunak:Bool)->MTLTexture? {
        let accent=tunak && look.lens.y==0 ? TunakInk(at:Double(look.air.z)):nil
        guard look.lettering != nil || accent != nil,let data=g.data else{return nil}
        g.setFillColor(gray:0,alpha:1)
        g.fill(CGRect(x:0,y:0,width:1280,height:720))
        accent?.draw(self)
        if let title=look.lettering {
            if !title.canWriteByHand {brush(title)}
            else if tunak {TunakInk.write(title,on:self,time:Double(look.air.z))}
            else {text(title)}
        }
        ink.replace(region:MTLRegionMake2D(0,0,1280,720),mipmapLevel:0,withBytes:data,bytesPerRow:1280)
        return ink
    }
}
