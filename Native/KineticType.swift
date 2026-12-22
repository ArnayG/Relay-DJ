import AppKit
import CoreText

// Only register the shipped faces with this process. System faces are
// resolved locally. Nothing in this layer changes the console typography.
enum ProjectorFonts {
    static let names=["HelveticaNeue","HelveticaNeue-Light","InstrumentSerif-Italic",
                      "Didot","Baskerville-Italic","GillSans-Light","InstrumentSerif-Regular"]
    static func register() {
        for name in Set(names) {
            #if TITLE_CHECK
            let url=URL(fileURLWithPath:"Fonts/\(name).ttf")
            guard FileManager.default.fileExists(atPath:url.path) else{continue}
            #else
            guard let url=Bundle.main.url(forResource:name,withExtension:"ttf",subdirectory:"Fonts") else{continue}
            #endif
            CTFontManagerRegisterFontsForURL(url as CFURL,.process,nil)
        }
    }
    static func face(_ index:Int,size:CGFloat)->NSFont {
        NSFont(name:names[index],size:size) ?? NSFont.systemFont(ofSize:size,weight:.regular)
    }
}

let typeNames=["Auto","Marquee","Dissolve","Duet","Nocturne","Tracking","Afterlight"]

/// A word is shaped once at design size. The cyan/red decks, pitch readouts
/// and waveform labels never share this cache. Font fallback retains script,
/// accents and ligatures. Both rows are measured before either is drawn.
private final class StageRun {
    let text:CTLine,width:Double,cap:Double
    private static let cache:NSCache<NSString,StageRun> = {
        let c=NSCache<NSString,StageRun>();c.countLimit=384;return c
    }()
    static func get(_ token:String,_ mode:Int)->StageRun {
        let s=[1,6].contains(mode) ? token.uppercased():token
        let key="\(mode):\(s)" as NSString
        if let glyphs=cache.object(forKey:key) {return glyphs}
        let glyphs=StageRun(s,mode)
        cache.setObject(glyphs,forKey:key)
        return glyphs
    }
    private init(_ s:String,_ mode:Int) {
        let face=ProjectorFonts.face(mode,size:100)
        let kern:[Double]=[0.4,8.2,0,0.7,0.2,2.2,2.6]
        let attr=NSAttributedString(string:s,attributes:[
            .font:face,.kern:kern[mode],
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String):true])
        text=CTLineCreateWithAttributedString(attr)
        width=max(1,CTLineGetTypographicBounds(text,nil,nil,nil))
        cap=face.capHeight
    }

    func draw(_ g:CGContext,_ x:Double,_ y:Double,scale:Double,ink:C,pass:Double?,accent:Bool) {
        g.saveGState();defer{g.restoreGState()}
        g.translateBy(x:x,y:y)
        g.scaleBy(x:scale,y:scale)
        g.textMatrix = .identity
        let origin=CGPoint(x:-width*0.5,y:-cap*0.5)
        g.textPosition=origin
        g.setFillColor(ink.cgColor)
        g.setTextDrawingMode(.fill)
        g.setShadow(offset:CGSize(width:0,height:-1.3),blur:4.2,color:CGColor(gray:0,alpha:0.86))
        CTLineDraw(text,g)
        guard let progress=pass else{return}
        // A narrow light moves through the active word. The gradient is
        // clipped to glyph coverage. It never paints a rectangle on the film.
        g.setShadow(offset:.zero,blur:0,color:nil)
        g.textPosition=origin
        g.setTextDrawingMode(.clip)
        CTLineDraw(text,g)
        let light=CGFloat(accent ? 1:0.91)
        let values:[CGFloat]=[1,1,1,0.10, 1,1,1,light, 1,1,1,0.16]
        guard let glow=CGGradient(colorSpace:CGColorSpaceCreateDeviceRGB(),colorComponents:values,
                                  locations:[0,0.5,1],count:3) else{return}
        let span=max(52,width*0.36)
        let center=(progress-0.5)*(width+span)
        g.drawLinearGradient(glow,start:CGPoint(x:center-span,y:-8),end:CGPoint(x:center+span,y:8),
                             options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
    }
}

extension VJFrame {
    func captions(_ lines:[Caption],at now:Double,reduced:Bool,accent:Bool,style:Int,
                  beat:Double,scene:Int=0,tint:Int?=nil) {
        var l=0,h=lines.count
        while l<h {let m=(l+h)/2;if lines[m].start<=now {l=m+1}else{h=m}}
        guard l>0 else{return}
        let n=l-1,line=lines[n]
        guard now<=line.end+0.42,let active=line.words.lastIndex(where:{$0.start<=now}) else{return}
        let automatic=[1,4,2,6,3,5][(n/3)%6]
        let mode=reduced ? 0:((1...6).contains(style) ? style:automatic)
        let runs=line.words.map{StageRun.get($0.word,mode)}
        let spacing=[26.0,39,21,27,24,28,27][mode]
        func advance(_ range:Range<Int>)->Double {
            range.reduce(0.0){$0+runs[$1].width} + Double(max(0,range.count-1))*spacing
        }
        let all=runs.indices,full=advance(all)
        let margin=[0.82,0.81,0.76,0.71,0.72,0.69,0.77][mode]
        let size=[0.92,1.2,1.96,1.48,1.52,1.16,1.60][mode]
        var rows=[all]
        let aim=width*margin
        if runs.count>1 && full*size>aim*1.48 {
            var split=1,imbalance=Double.infinity
            for i in 1..<runs.count {
                let gap=abs(advance(0..<i)-advance(i..<runs.count))
                if gap<imbalance {split=i;imbalance=gap}
            }
            rows=[0..<split,split..<runs.count]
        }
        let longest=max(1,rows.map{advance($0)}.max() ?? 1)
        let scale=min(size,aim/longest)
        let cap=runs[0].cap*scale
        let lineGap=scale*112
        let age=now-line.start,remaining=line.end-now
        let entrance=reduced ? 0:pow(1-clamp(age/0.46),3)
        let exit=reduced ? 0:pow(clamp((-remaining-0.05)/0.37),2)
        let elapsed=clamp(age/max(0.15,line.end-line.start))
        // The pen and foreground word already register the attack. Keep
        // the whole block still so eyes do not have to refocus each beat.
        let zoom=reduced ? 1:1+0.008*elapsed
        var anchor=0.0
        switch mode {
        case 0:anchor = -height*0.17
        case 1:anchor = -height*0.04
        case 2:anchor=height*0.018
        case 3:anchor = -height*0.08
        case 4:anchor = -height*0.135
        case 5:anchor = -height*0.12
        default:anchor=height*0.04
        }
        let warm=[14,23,25,27,31,35,39,40].contains(scene)
        let neutral=color(warm ? 0xfff2da:0xe5edf2)
        let inspired=color(tint ?? (warm ? 0xffdfaa:0x9acee7))
        let lit=neutral.blended(withFraction:0.18,of:inspired) ?? neutral
        g.saveGState();defer{g.restoreGState()}
        g.setShouldAntialias(true)
        g.setShouldSmoothFonts(false)
        g.setAlpha((1-exit)*(1-0.38*entrance))
        g.translateBy(x:0,y:anchor)
        g.scaleBy(x:zoom,y:zoom)
        // Soft exposure falloff follows the print area. Keep the edges of
        // the screen clear and retain the moving lights behind the words.
        let bright=[35,36,37,38].contains(scene)
        let shadow:CGFloat=bright ? 0.63:0.40
        let vals:[CGFloat]=[0,shadow,0,shadow*0.88,0,0]
        if let shade=CGGradient(colorSpace:CGColorSpaceCreateDeviceGray(),colorComponents:vals,
                                 locations:[0,0.53,1],count:3) {
            g.saveGState()
            g.scaleBy(x:longest*scale*0.90+105,y:max(154,cap*1.8)+Double(rows.count-1)*lineGap*0.68)
            g.drawRadialGradient(shade,startCenter:.zero,startRadius:0,endCenter:.zero,endRadius:1,options:[])
            g.restoreGState()
        }
        for (r,range) in rows.enumerated() {
            let span=advance(range)*scale,sign:Double=r==0 ? 1:-1
            var y=(Double(rows.count-1)*0.5-Double(r))*lineGap
            var x = -span/2
            switch mode {
            case 1:y-=20*entrance
            case 2:x-=18*entrance+9*(1-elapsed);y-=24*entrance
            case 3:x-=sign*(16*entrance+5*(1-elapsed))
            case 4:x+=sign*(12*(0.5-elapsed)+30*entrance)
            case 5:y-=12*entrance
            case 6:y+=18*entrance
            default:break
            }
            for i in range {
                let run=runs[i],word=line.words[i]
                let center=x+run.width*scale/2
                let voiced=now>=word.start && now<=word.end+0.06
                let progress=clamp((now-word.start)/max(0.08,word.end-word.start))
                let strike=voiced && !reduced ? exp(-7*progress):0
                let focus=reduced ? 1:clamp((now-word.start+0.16)/0.26)
                let travel=Double(i-range.lowerBound)/Double(max(1,range.count-1))-0.5
                let tracking=mode==1 ? travel*(18*entrance+6*(1-elapsed)):0
                let lift=mode==2 ? 7*(focus-1):mode==4 ? 3.7*strike:0
                let opacity=reduced ? 1:voiced ? 1:i<active ? 0.92:0.72
                let ink=(voiced ? lit:neutral).withAlphaComponent(opacity)
                let magnification=mode==6 ? 1+0.025*strike:1
                run.draw(g,center+tracking,y+lift,scale:scale*magnification,ink:ink,
                         pass:voiced && !reduced ? progress:nil,accent:accent)
                x+=(run.width+spacing)*scale
            }
        }
    }
}
