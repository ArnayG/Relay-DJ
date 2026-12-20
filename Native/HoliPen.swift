import Foundation
import CoreText
import Metal

/// Typeset once on the film worker. Preserve Hindi shaping by revealing a
/// whole shaped run per word. Its Latin reading shares the same pen clock.
final class HoliPen {
    private struct Reference:Decodable {
        struct Line:Decodable {let start:Double,text:String}
        let key:String,approved:Bool,duration:Double,lines:[Line]
    }
    private struct Alignment:Decodable {
        struct Token:Decodable {let line:Int,start:Double}
        struct Row:Decodable {let sourceIndex:Int}
        let key:String,approved:Bool,words:[Token],lines:[Row]
    }
    private struct Run {
        let line:CTLine,width:Double
        init(_ s:String,_ font:CTFont) {
            let attrs=[NSAttributedString.Key(kCTFontAttributeName as String):font as Any,
                       NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String):true as Any]
            let shaped=CTLineCreateWithAttributedString(NSAttributedString(string:s,attributes:attrs))
            line=shaped;width=CTLineGetTypographicBounds(shaped,nil,nil,nil)
        }
    }
    private struct Row {
        let start,end:Double,times:[Double],hindi,reading:[Run]
    }
    private let canvas:DakitiPen
    private var key:String?
    private var rows=[Row]()
    init?(_ device:MTLDevice) {
        guard let canvas=DakitiPen(device) else{return nil}
        self.canvas=canvas
    }
    private func prepare(_ id:String) {
        key=id;rows=[]
        let source=dataRoot.appendingPathComponent("synced-lyrics/"+id+".json")
        guard let ref=decodeLocal(Reference.self,at:source),ref.key==id,ref.approved,
              abs(ref.duration-288.9)<0.15 else{return}
        let refined=decodeLocal(Alignment.self,at:dataRoot.appendingPathComponent("refined-lyrics/"+id+".json"))
        let roman=RomanLyrics(root:dataRoot)
        let url=Bundle.main.url(forResource:"TiroDevanagariHindi-Italic",withExtension:"ttf",subdirectory:"Fonts")
        let face=url.flatMap{CGDataProvider(url:$0 as CFURL)}.flatMap{CGFont($0)}
        func font(_ size:Double)->CTFont {
            if let face {return CTFontCreateWithGraphicsFont(face,size,nil,nil)}
            return CTFontCreateWithName("ITFDevanagari-Medium" as CFString,size,nil)
        }
        let big=font(73),small=font(42)
        for (i,line) in ref.lines.enumerated() {
            let raw=line.text.split(separator:" ").map{String($0)}
            guard !raw.isEmpty else{continue}
            var stop=min(line.start+4.1,i+1<ref.lines.count ? ref.lines[i+1].start:line.start+3.6)
            var times=raw.indices.map{line.start+Double($0)/Double(raw.count)*(stop-line.start-0.22)}
            if let a=refined,a.key==id,a.approved,let j=a.lines.firstIndex(where:{$0.sourceIndex==i}) {
                let measured=a.words.filter{$0.line==j}.map(\.start)
                if measured.count==raw.count {
                    times=measured
                    if let last=times.last {stop=max(stop,last+0.31)}
                }
            }
            let reading=raw.map{roman.text($0).replacingOccurrences(of:"pichkaari",with:"pichkari")}
            rows.append(Row(start:times[0]-0.11,end:stop,times:times,
                hindi:raw.map{Run($0,big)},reading:reading.map{Run($0,small)}))
        }
    }
    private func title(_ row:Row,_ time:Double,proof:StageFilm.InkProof?) {
        let g=canvas.g
        let hook=(72.6...74).contains(row.start) || (88.6...90).contains(row.start)
        let end=row.end
        let opacity=clamp((end-time)/0.14)
        let count=row.times.count
        let split=hook ? 2:(count+1)/2
        let half=split<count && (hook || count>=6)
        let cut=half ? row.times[split]-0.1:end
        let second=time>=cut
        let range=second ? split..<count:0..<(half ? split:count)
        guard !range.isEmpty else{return}
        let centered=hook || row.start<16 || row.start>217
        let left=Int(row.start/4)%2==0
        let center=centered ? 640.0:(left ? 390.0:890.0)
        let maxWidth=centered ? 910.0:650.0
        g.saveGState();defer{g.restoreGState()}
        g.translateBy(x:center,y:564)
        g.scaleBy(x:1,y:-1)
        g.rotate(by:0.035)
        g.setAlpha(opacity*(second ? 1:clamp((cut-time)/0.09)))
        g.textMatrix = .identity
        func write(_ runs:[Run],_ space:Double,_ y:Double,_ light:Double){
            let width=range.reduce(-space){$0+runs[$1].width+space}
            let scale=min(hook && !second ? 1.28:1,maxWidth/max(width,1))
            g.saveGState();defer{g.restoreGState()}
            g.translateBy(x:0,y:y);g.scaleBy(x:scale,y:scale)
            var x = -width/2
            g.setFillColor(gray:light,alpha:1)
            for i in range {
                let run=runs[i]
                let limit=min(end,i+1<count ? row.times[i+1]:end)
                let length=clamp((limit-row.times[i])*0.61,0.11,0.39)
                let finish=min(row.times[i]+length-0.14,(second ? end:cut)-0.19)
                let f=clamp((time-finish+length)/length)
                if f>0 {
                    g.saveGState()
                    if f<1 {
                        let edge=x-12+(run.width+39)*f
                        g.beginPath();g.move(to:CGPoint(x:x-24,y:-55))
                        g.addLine(to:CGPoint(x:edge-9,y:-55));g.addLine(to:CGPoint(x:edge+9,y:106))
                        g.addLine(to:CGPoint(x:x-24,y:106));g.closePath();g.clip()
                    }
                    g.textPosition=CGPoint(x:x,y:0);CTLineDraw(run.line,g)
                    if f>0.1 && opacity>0.05 {proof?.visible=true}
                    g.restoreGState()
                }
                x+=run.width+space
            }
        }
        write(row.hindi,17,0,1);write(row.reading,10,-60,0.9)
        // The headline extends into a fine sign-painter's flourish.
        let age=(time-(second ? cut:row.start))
        let extent=min(maxWidth*0.45,145+Double(range.count)*38)
        for sign in [-1.0,1.0] {
            trace(48,clamp(age*1.45),2,0.82){u in
                let a=5.5*u
                return CGPoint(x:sign*(extent+8+u*52+10*sin(a)),y:-21+6*cos(a)+15*u*u)
            }
        }
    }
    private func trace(_ steps:Int,_ phase:Double,_ width:Double,_ light:Double,_ point:(Double)->CGPoint){
        guard phase>0,light>0 else{return}
        let g=canvas.g
        g.beginPath();g.move(to:point(0))
        for j in 1...steps {g.addLine(to:point(phase*Double(j)/Double(steps)))}
        g.setStrokeColor(gray:light,alpha:1);g.setLineWidth(width);g.strokePath()
    }
    // Flourishes are shot cues, independent of the lyrics switch. No
    // integration over wall time, so scrubbing lands on the same drawing.
    private func accents(_ t:Double) {
        let g=canvas.g
        func spray(_ at:Double,_ x:Double,_ y:Double,_ side:Double,_ size:Double) {
            let a=t-at
            guard a>0,a<1.85 else{return}
            g.saveGState();defer{g.restoreGState()}
            g.translateBy(x:x,y:y);g.scaleBy(x:side*size,y:size)
            for j in 0..<9 {
                let k=Double(j),f=clamp((a-k*0.041)*1.6),tail=clamp((a-0.38-k*0.03)*1.11)
                guard f>tail else{continue}
                func p(_ u:Double)->CGPoint {
                    let h=145+18*k
                    return CGPoint(x:u*(495-21*k),y:(110-k*26)*u-h*3.3*u*(1-u)+6*sin(u*11+k))
                }
                trace(38,1, j%3==0 ? 3:1.4,0.75){p(tail+(f-tail)*$0)}
                for n in 0...2 {
                    let d=Double(n)*0.048
                    let v=p(f+d),r=(3.4-d*19)*(1-tail)
                    g.setFillColor(gray:0.98,alpha:1)
                    g.fillEllipse(in:CGRect(x:v.x-r,y:v.y-r+d*168,width:2*r,height:r*2))
                }
            }
        }
        func block(_ at:Double,_ x:Double,_ y:Double,_ scale:Double,_ dir:Double) {
            let age=t-at
            guard age>=0,age<2.4 else{return}
            g.saveGState();defer{g.restoreGState()}
            g.translateBy(x:x,y:y);g.rotate(by:age*dir*0.34)
            g.scaleBy(x:scale,y:scale);g.setAlpha(clamp((2.4-age)*1.55))
            for i in 0..<18 {
                g.rotate(by:2*pi/18)
                let f=clamp((age-Double(i)*0.021)*2.55)
                for j in 0...1 {
                    let r=Double(j)*24
                    trace(30,f,2.2,0.9){u in
                        let a=u*2*pi
                        return CGPoint(x:(24-r*0.4)*sin(a)*sin(u*pi),y:91+(52-r)*(1-cos(a)))
                    }
                }
                if f>0.65 {
                    g.setFillColor(gray:0.9,alpha:1)
                    g.fillEllipse(in:CGRect(x:-3,y:197+f*15,width:6,height:6))
                }
            }
            for r in [78.0,84.0,223.0] {
                trace(125,clamp(age*1.22),1.5,0.76){u in CGPoint(x:r*cos(u*2*pi),y:r*sin(u*2*pi))}
            }
        }
        // Bus splash, powder basin, pink reveal, yellow whip cut, overhead
        // colour throws and the night courtyard's strings of lights.
        spray(3.7,805,324,-1,1.34);spray(10.89,654,265,1,1.12);spray(13.64,570,350,1,1.3)
        spray(47.2,386,422,1,1.4);spray(70.86,351,414,1,1.3);spray(71.28,953,412,-1,1)
        block(73.23,59,315,1.14,1);block(73.49,1221,315,1.14,-1)
        spray(75.37,936,440,-1,0.96)
        block(77.2,995,222,0.58,1);spray(79.33,130,489,1,1.04)
        spray(83.24,1132,434,-1,1.27);block(85.25,162,257,0.63,-1)
        block(89.27,1271,355,1.33,-1);spray(93.2,367,456,1,1.2)
        for cue in [106.0,121.5,137.3,149.3,165.3,181.3,189.3,213.3,277.3] where t>=cue && t<cue+7 {
            block(cue,70,332,1.2,1);block(cue+0.25,1210,332,1.2,-1)
            spray(cue+3.95,106,496,1,1.28);spray(cue+4.36,1174,496,-1,1.28)
        }
        // The camera pulls wide over the night courtyard. Draw two swags
        // out from the corners, then strike each bulb along the wire in turn.
        for at in [231.28,237.28,245.28] {
            let a=t-at
            guard a>=0,a<4.2 else{continue}
            g.saveGState()
            g.setAlpha(clamp((4.2-a)/0.93))
            for side in [-1.0,1.0] {
                let length=at>245 ? 680.0:526.0
                func wire(_ u:Double)->CGPoint {
                    let sag=0.5-0.5*cos(2*pi*u)
                    return CGPoint(x:640+side*(650-u*length),y:5+u*48+sag*(64+6*sin(3*a+u)))
                }
                let phase=clamp(a/1.36)
                trace(80,phase,1.45,0.72,wire)
                for i in 1...17 {
                    let u=Double(i)/18,age=a-u*1.36
                    if age<0 {continue}
                    let pt=wire(u),d=6+cos(Double(i)*4)*3.4
                    let r=2.5+3.5*exp(-age*7)
                    trace(2,1,1,0.67){v in CGPoint(x:pt.x,y:pt.y+d*v)}
                    g.setFillColor(gray:1,alpha:1)
                    g.fillEllipse(in:CGRect(x:pt.x-r,y:pt.y+d,width:2*r,height:2.5*r))
                    if i%3==1 {
                        trace(36,clamp(age*2.4),1.6,0.88){v in
                            let q=v*2*pi
                            return CGPoint(x:pt.x+10*sin(q),y:pt.y+d+3+13*(1-cos(q)))
                        }
                    }
                }
            }
            g.restoreGState()
        }
        // A cool blue cutaway back to the bus interrupts the dance.
        // Brief broken ink lines follow the vanishing point down the aisle.
        for at in [257.44,266.16] {
            let a=t-at
            guard a>=0,a<1.83 else{continue}
            for side in [-1.0,1.0] {
                for i in 0...6 {
                    let v=Double(i)/7
                    let f=clamp((a-v*0.8)*3)
                    trace(8,f,1.6,0.7*clamp((1.83-a)*2)){q in
                        let u=v+q*0.095
                        return CGPoint(x:640+side*(53+519*u*u),y:278-210*u*u)
                    }
                }
            }
        }
    }
    func draw(_ look:StageFilm.Look)->MTLTexture? {
        guard look.lens.y==0,let data=canvas.g.data else{return nil}
        let t=Double(look.air.z)
        canvas.g.setFillColor(gray:0,alpha:1);canvas.g.fill(CGRect(x:0,y:0,width:1280,height:720))
        accents(t)
        if look.air.w>0,let id=look.lyricReference {
            if key != id {prepare(id)}
            let now=t-Double(look.lens.x)
            if (look.air.x>=1 || now>=73.12),let row=rows.last(where:{$0.start<=now}),now<row.end {
                title(row,now,proof:look.bilingualProof)
            }
        }
        canvas.ink.replace(region:MTLRegionMake2D(0,0,1280,720),mipmapLevel:0,withBytes:data,bytesPerRow:1280)
        return canvas.ink
    }
}
