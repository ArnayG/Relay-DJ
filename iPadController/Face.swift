import SwiftUI

private extension Color {
    init(_ rgb: Int) {
        self.init(red:Double((rgb>>16)&255)/255,green:Double((rgb>>8)&255)/255,blue:Double(rgb&255)/255)
    }
}
private let console = Color(RelaySkin.console), edge = Color(RelaySkin.border), ink = Color(RelaySkin.bg)
private let paper = Color(RelaySkin.white), gray = Color(RelaySkin.muted), amber = Color(RelaySkin.gold)
private let lime = Color(RelaySkin.mint), channels = [Color(RelaySkin.blue),Color(RelaySkin.red)]

struct KeyMotion {
    let begin = Date.timeIntervalSinceReferenceDate
    var end: Double?
    func depth(_ now: Double) -> Double {
        let elapsed = max(0, now - begin)
        let lift = end.map { now - max(begin + 0.095, $0) } ?? 0
        if lift >= 0.17 { return 0 }
        return min(1,elapsed/0.042) * (lift <= 0 ? 1 : exp(-lift*21)*cos(lift*36))
    }
}

struct ControllerFace: View {
    let panel: Panel
    let host: String
    var pressed = [String: Double]()
    var motions = [String:KeyMotion]()
    var body: some View {
        if motions.isEmpty { drawBoard(Date.timeIntervalSinceReferenceDate) }
        else {
            TimelineView(.animation) { tick in drawBoard(tick.date.timeIntervalSinceReferenceDate) }
        }
    }
    private func drawBoard(_ now: Double) -> some View {
        Canvas { context, size in
            context.scaleBy(x:size.width/Panel.size.width, y:size.height/Panel.size.height)
            Painter(g:context).draw(panel,host,pressed,motions,now)
        }
    }
}

private struct Painter {
    let g: GraphicsContext
    func box(_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ c:Color,_ corner:Double = 0) {
        g.fill(Path(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerRadius:corner),with:.color(c))
    }
    func gradient(_ rect:CGRect,_ top:Color,_ bottom:Color,_ radius:Double = 4) {
        g.fill(Path(roundedRect:rect,cornerRadius:radius),
               with:.linearGradient(Gradient(colors:[top,bottom]),
                    startPoint:CGPoint(x:rect.midX,y:rect.minY),endPoint:CGPoint(x:rect.midX,y:rect.maxY)))
    }
    func text(_ name:String,_ x:Double,_ y:Double,_ size:Double,_ c:Color=paper,_ width:Double=150,
              _ mono:Bool=false,_ align:UnitPoint = .center) {
        let t = Text(name).font(.custom(RelaySkin.face(name,size,mono:mono,black:name=="RELAY"),fixedSize:size))
            .foregroundColor(c)
        let resolved = g.resolve(t)
        let measured = resolved.measure(in:CGSize(width:5000,height:60))
        var local = g
        local.translateBy(x:x,y:y)
        local.scaleBy(x:min(1,width/max(1,measured.width)),y:1)
        local.draw(resolved,at:.zero,anchor:align)
    }
    func disc(_ x:Double,_ y:Double,_ r:Double,_ c:Color) {
        g.fill(Path(ellipseIn:CGRect(x:x-r,y:y-r,width:r*2,height:r*2)), with:.color(c))
    }
    func rim(_ x:Double,_ y:Double,_ r:Double,_ c:Color,_ w:Double=1,
             _ start:Double = -90,_ end:Double = 270) {
        var p = Path()
        p.addArc(center:CGPoint(x:x,y:y),radius:r,startAngle:.degrees(start),endAngle:.degrees(end),clockwise:false)
        g.stroke(p,with:.color(c),lineWidth:w)
    }
    func spoke(_ x:Double,_ y:Double,_ angle:Double,_ a:Double,_ b:Double,_ c:Color,_ w:Double=1) {
        var p = Path()
        p.move(to:CGPoint(x:x+sin(angle)*a,y:y-cos(angle)*a))
        p.addLine(to:CGPoint(x:x+sin(angle)*b,y:y-cos(angle)*b))
        g.stroke(p,with:.color(c),lineWidth:w)
    }
    func draw(_ panel: Panel,_ host:String,_ pressed:[String:Double],_ motions:[String:KeyMotion],_ now:Double) {
        let s = panel.state
        let phoneDials = (s.phonesLevel == nil ? 0 : 1) + (s.phonesMix == nil ? 0 : 1)
        gradient(CGRect(origin:.zero,size:Panel.size),Color(0x3a3b3d),Color(0x2d2e30),0)
        box(440,64,320,736,ink)
        box(442,64,316,736,Color(0x252628))
        gradient(CGRect(x:0,y:0,width:1200,height:64),Color(0x393a3b),Color(0x212223),0)
        if panel.page.isVisual {
            if s.layering == true || s.assist {
                let status=s.layering == true ? s.mashup ?? "Mashup" : s.message
                text(String(status.prefix(39)),600,686,12,gray,282)
            } else {
                text(String(s.message.prefix(60)),708,32,16,gray,473,false,.leading)
                if let index=s.decks.firstIndex(where:{$0.pfl==true}) {
                    text(index==0 ? "PFL A":"PFL B",600,688,12,amber,270,true)
                }
            }
        } else if s.layering == true {
            box(409,9,288,46,ink,3)
            text("MASHUP",421,22,12,amber,258,true,.leading)
            text(String((s.mashup ?? "Both decks live").prefix(48)),421,40,16,paper,263,false,.leading)
            text(String(s.message.prefix(39)),600,686,12,gray,282)
        } else if s.assist {
            let style = s.styles.indices.contains(s.style) ? s.styles[s.style] : "Transition"
            if let slot=panel.parts.first(where:{$0.action=="style"})?.bounds {
                let rated=s.recommended?.contains(s.style)==true
                text((rated ? "★  ":"")+style.uppercased() + "  ▾",slot.midX,32,slot.width<220 ? 16:19,rated ? lime:paper,slot.width-13)
            }
            text(String(s.message.prefix(39)),600,686,12,gray,282)
        } else {
            text(s.message.isEmpty ? "Select and load tracks on the Mac" : String(s.message.prefix(105)),
                 416,32,16,gray,760,false,.leading)
            if let available = s.pflAvailable {
                let monitored = s.decks.firstIndex { $0.pfl == true }
                let route = monitored.map { $0 == 0 ? "PFL A" : "PFL B" } ?? "PFL OFF"
                text(available ? route : "PFL  /  SELECT HEADPHONES ON THE MAC",600,688,
                     12,available && monitored != nil ? amber : gray,270,true)
            }
        }
        for i in 0...1 {
            let x = Double(i)*760, c = channels[i], d = s.decks[i]
            box(x+12,76,416,66,console)
            box(x+21,89,39,39,c,1)
            text(i == 0 ? "A" : "B",41+x,109,24,ink)
            let title = String(d.title.prefix(35)) + (d.title.count>35 ? "…" : "")
            text(title,x+72,96,20,paper,214,false,.leading)
            text("KEY  " + d.key,x+72,122,14,gray,72,true,.leading)
            if d.pitchSelected {
                let target = d.pitchKey ?? s.decks[1-i].key
                let to = i == 0 ? "→ B  " : "→ A  "
                text(to+target,x+142,122,15,channels[1-i],74,true,.leading)
                let guide: String
                if d.pitchBusy == true { guide = "PREPARING" }
                else if d.pitchReady != true { guide = "CAPTURE A CLIP" }
                else if d.pitchPattern.isEmpty { guide = "PADS READY" }
                else { guide = d.pitchPattern.prefix(8).map { String($0+1) }.joined(separator:" ") }
                text(guide,x+226,122,15,d.pitchReady == true && d.pitchBusy != true ? c : gray,140,true,.leading)
            } else if d.quantized != nil {
                if d.tempo > 0 && d.bpm > 0 {
                    text(String(format:"NATIVE %.1f",d.bpm/d.tempo),x+157,122,14,gray,100,true,.leading)
                }
                for beat in 0..<4 {
                    box(x+270+Double(beat)*21,117,16,10,d.beatIndex==beat ? c : edge,2)
                }
            }
            text(d.bpm > 0 ? String(format:"%.2f",d.bpm) : "—",x+414,100,30,c,114,true,.trailing)
            text("BPM",x+414,125,12,gray,60,false,.trailing)
            if panel.pickSide == i {
                shelfHeader(panel,i)
            } else {
                text("TEMPO",x+391,619,11)
                let rate=pressed["\(i)/tempo/0"] ?? d.tempo
                text(String(format:"%+.2f%%",100*(rate-1)),x+391,636,14,c,75,true)
            }
            if !s.showsPFL {
                text(i == 0 ? "1" : "2",500+Double(i)*200,481,15,c)
            }
            let mx = i == 0 ? 568.0 : 621.0
            // The full 21 segments fit below the advertised output dials.
            let step = 20.0 - Double(phoneDials)*5
            let height = 13.0 - Double(phoneDials)*3
            for j in 0...20 {
                let y = 640-Double(20-j)*step
                let light = j<2 ? channels[1] : j<6 ? amber : lime
                box(mx,y,11,height,d.level > pow(10,-Double(j)*0.08) ? light : light.opacity(0.16),1)
                if i==0 && j%5==0 { text(String(3-j*2),600,y+height/2,11,gray,36,true) }
            }
            for sy in [76.0,780] {
                let sx = i == 0 ? 453.0 : 747.0
                disc(sx,sy,5,ink); spoke(sx,sy,0.74,-3,3,gray,1)
            }
        }
        text("CH LEVEL",600,phoneDials == 2 ? 428 : phoneDials == 1 ? 321 : 221,11,gray)
        text("CROSSFADER",600,774,11,gray)
        for p in panel.parts {
            let down = pressed[p.id] != nil
            let v = pressed[p.id] ?? p.value
            switch p.kind {
            case .jog: platter(p,s.decks[p.deck],down)
            case .dial: dial(p,v,s.decks[p.deck],assist:s.assist)
            case .vertical,.horizontal: fader(p,v)
            case .transport,.key,.pad:
                let depth = motions[p.id]?.depth(now) ?? 0
                let r = p.bounds
                var ctx = g
                if depth != 0 {
                    box(r.minX,r.minY,r.width,r.height,ink,3)
                    ctx.translateBy(x:r.midX,y:r.midY+2.8*depth)
                    ctx.scaleBy(x:1-0.044*depth,y:1-0.086*depth)
                    ctx.translateBy(x:-r.midX,y:-r.midY)
                }
                let painter = Painter(g:ctx)
                if p.action=="pickLoad" { painter.pickRow(p,s) }
                else { painter.button(p,host,s.decks[p.deck]) }
                if depth>0 {
                    painter.box(r.minX,r.minY,r.width,r.height,Color.black.opacity(0.26*depth),3)
                    painter.box(r.minX+2,r.minY+2,r.width-4,2,Color.black.opacity(0.6*depth))
                    painter.box(r.minX+3,r.maxY-1.5,r.width-6,1.5,paper.opacity(0.6*depth))
                }
            }
        }
    }
    private func shelfHeader(_ panel:Panel, _ side:Int) {
        let x = Double(side)*760, state = panel.state
        guard case .picks(_,_,let half) = panel.page, let shelf = state.shelf else { return }
        box(x+10,150,420,568,ink,3)
        text("SUGGESTED NEXT",x+24,167,18,amber,194,true,.leading)
        let start = half*Panel.pickRows
        let range = shelf.count == 0 ? "0" : "\(start+1)–\(min(start+Panel.pickRows,shelf.count)) / \(shelf.count)"
        let deck = "LOAD " + (side == 0 ? "A" : "B")
        text("PAGE \(shelf.page)    \(range)",x+24,191,14,gray,130,true,.leading)
        text(state.pickLock ?? deck,x+166,191,14,state.pickLock == nil ? channels[side] : amber,99,true,.leading)
        if state.pickArm == nil {
            text("TAP A TRACK",x+411,168,14,gray,126,true,.trailing)
            text(state.pickLock == nil ? "TO LOAD" : "LOCKED",x+411,190,14,gray,126,true,.trailing)
        }
        if state.suggestions?.isEmpty != false {
            text(state.pickPrompt ?? "Updating picks…",x+220,442,18,gray,380)
        }
    }

    private func pickRow(_ p:Part, _ state:PadState) {
        guard let rows = state.suggestions, rows.indices.contains(Int(p.value)) else { return }
        let n = Int(p.value), item = rows[n], r = p.bounds
        let x = r.minX, y = r.minY
        let emphasis = item.special || item.word ? amber : channels[p.deck]
        let live = p.enabled ? 1.0 : 0.52
        func clip(_ name:String, _ length:Int) -> String {
            name.count <= length ? name : String(name.prefix(length-1))+"…"
        }
        box(x,y,r.width,r.height,Color(n%2 == 0 ? 0x26292b : 0x1e2022))
        box(x,y,r.width,1,Color.white.opacity(0.09))
        if item.special { box(x,y,4,r.height,amber.opacity(live)) }
        text(String(format:"%02d",n+1),x+21,y+20,15,gray.opacity(live),26,true)
        let compact=r.width<400
        text(clip(item.title,compact ? 24:31),x+43,y+19,compact ? 17:19,paper.opacity(live),r.width-164,false,.leading)
        text(clip(item.artist,compact ? 29:37),x+43,y+41,15,gray.opacity(live),r.width-174,false,.leading)
        let stats = [item.bpm,item.key].filter { !$0.isEmpty }.joined(separator:"   ")
        text(stats,r.maxX-13,y+19,16,paper.opacity(live),96,true,.trailing)
        let time = state.cueLabel(item.at)
        let soon = (state.secondsToPick(item.at) ?? 100)<6
        text(time,r.maxX-13,y+41,16,(soon ? amber : lime).opacity(live),108,true,.trailing)
        text(clip(item.move.uppercased(),21),x+14,y+65,15,emphasis.opacity(live),135,true,.leading)
        let reason=item.reason
        let middle=reason.index(reason.startIndex,offsetBy:reason.count/2)
        if compact,reason.count>25,let split=reason[middle...].firstIndex(of:" ") ?? reason[..<middle].lastIndex(of:" ") {
            text(clip(String(reason[..<split]),31),x+157,y+56,13,gray.opacity(live),r.width-169,false,.leading)
            text(clip(String(reason[reason.index(after:split)...]),31),x+157,y+71,13,gray.opacity(live),r.width-169,false,.leading)
        }else {
            text(clip(item.reason,compact ? 30:43),x+157,y+65,14,gray.opacity(live),r.width-169,false,.leading)
        }
    }
    func button(_ p:Part,_ host:String,_ deck:PadDeck) {
        guard p.action != "style" || !p.label.isEmpty else { return }
        let r = p.bounds, x = r.midX, y = r.midY
        if p.action == "timing" {
            let lines=p.label.components(separatedBy:"\n")
            if lines.count==2 {
                text(lines[0],x,y-10,12,gray,r.width-10,true)
                text(lines[1],x,y+8,19,paper,r.width-10,true)
            } else {
                text(p.label,x,y,14,p.label.hasPrefix("HELD ") ? lime : gray,r.width-8,true)
            }
            return
        }
        let cue = p.action == "cue", pad = p.kind == .pad
        let color = cue ? amber : channels[p.deck]
        let pitch = pad && deck.pitchSelected
        let next = pitch && deck.nextPitchPad == Int(p.value)
        let base:Int
        switch p.action {
        case "launch","takeover": base = 0x63503b
        case "queueMix": base = p.lit ? 0x51432f : 0x38393b
        case "stem": base = p.lit ? 0x34383a : 0x252628
        case "stemSolo": base = p.lit ? 0x594631 : 0x2e3032
        case "play","cue": base = 0x2d2e31
        case "pad" where pitch:
            base = p.lit ? (p.deck == 0 ? RelaySkin.blue : RelaySkin.red) :
                next ? 0x594328 : p.enabled ? 0x33373a : 0x28292b
        case "pad": base = p.lit ? 0x454649 : 0x393b3e
        case "mode": base = p.lit ? 0x212326 : 0x393b3e
        default: base = p.lit ? 0x252628 : 0x38393b
        }
        box(r.minX,r.minY+1,r.width,r.height,Color(0x4d4f50),3)
        box(r.minX,r.minY,r.width,r.height,ink,3)
        let cap = r.insetBy(dx:1.5,dy:1.5)
        func blend(_ ratio:Double,_ target:Double) -> Color {
            func channel(_ shift:Int) -> Double {
                Double((base >> shift) & 255)/255*(1-ratio)+target*ratio
            }
            return Color(red:channel(16),green:channel(8),blue:channel(0))
        }
        gradient(cap,blend(0.10,1),blend(0.26,0),2)
        box(cap.minX+2,cap.minY+1,cap.width-4,1,Color.white.opacity(0.21))
        box(cap.minX+1,cap.maxY-2,cap.width-2,2,Color.black.opacity(0.46))
        guard p.enabled || (pitch && deck.pitchPrinted == true) else {
            text(p.label,x,y,14,gray.opacity(0.45),r.width-12,true)
            return
        }
        switch p.action {
        case "pickTrial":
            let tint=p.lit ? amber:channels[p.deck]
            box(x-13,y-20,26,3,tint,1)
            text(p.label,x,y+6,16,tint,r.width-8,true)
        case "disconnect" where r.width<90:
            disc(r.minX+11,y-8,3.5,lime)
            text(p.label,x+5,y-8,15,p.label=="USB" ? lime : paper,r.width-23,true)
            text("LINK",x,y+10,12,gray,r.width-9,true)
        case "openPicks","pickHalf","pickPage","pickArm","closePicks":
            let tint = p.action=="pickArm" ? lime : p.action=="closePicks" ? channels[p.deck] : amber
            if p.lit {box(r.minX+6,y-7,3,14,tint,1)}
            text(p.label,x+(p.lit ? 3:0),y,18,tint,r.width-(p.lit ? 20:12),true)
        case "disconnect" where r.width<200:
            disc(r.minX+14,y-8,4,lime)
            text(String(host.prefix(23)),r.minX+25,y-8,15,paper,r.width-35,false,.leading)
            text(p.label,r.minX+25,y+10,12,gray,r.width-35,true,.leading)
        case "disconnect":
            text("RELAY",54,y,23,paper,68)
            disc(99,y,4,lime)
            text(String(host.prefix(23)),111,y-8,15,paper,120,false,.leading)
            text(p.label,111,y+10,12,gray,118,false,.leading)
        case "openVisuals" where p.label != "VJ":
            text("‹  VJ",x,y-9,16,paper,r.width-12,true)
            text(p.label,x,y+10,13,gray,r.width-12,true)
        case "openVisuals","returnDJ":
            let entry = p.action=="openVisuals"
            if entry {
                disc(r.minX+13,y,5,ink)
                disc(r.minX+13,y,3.5,p.lit ? lime:edge)
            }
            text(p.label,x+(entry ? 6:0),y,19,entry && p.lit ? lime:paper,r.width-14,true)
        case "vjScreen","openOutputs","openLooks","vjProjection","vjLED","vjFocus","vjWall","sceneBank","vjAuto","vjWords","vjRoman","vjMotion","vjScene","style":
            let title:String
            switch p.action {
            case "vjScreen": title="MAIN OUT"
            case "openOutputs": title="OUTPUT  ›"
            case "vjProjection": title="MAIN MODE"
            case "openLooks": title="VISUALS  ›"
            case "vjFocus": title="FOCUS"
            case "vjWall": title="WALL"
            case "vjLED": title="LED OUT"
            case "sceneBank": title="SCENES  ▾"
            case "vjAuto": title="AUTO  ›"
            case "vjWords": title="LYRICS"
            case "vjRoman": title="SCRIPT"
            case "vjMotion": title="MOTION  ›"
            case "style": title="MIX STYLE  ▾"
            default: title=p.value==0 ? "FOLLOW" : String(format:"SCENE %02d",Int(p.value))
            }
            let tint = ["vjScreen","vjLED","openOutputs"].contains(p.action) ? lime:amber
            if p.lit {box(r.minX+6,y-6,3,12,tint,1)}
            text(title,x,y-11,11,gray,r.width-12,true)
            text(p.label.uppercased(),x+(p.lit ? 3:0),y+9,16,p.lit ? tint:paper,
                 r.width-(p.lit ? 21:12),true)
        case "play","cue":
            text(p.label,x+5,y,18,cue ? amber : paper)
            disc(r.minX+13,y,5,ink)
            disc(r.minX+13,y,3.5,p.lit || cue ? color : edge)
        case "tempoStep":
            if p.value < 0, deck.beatFX != nil {
                text("TEMPO .02%",x,r.minY-10,12,color,r.width,true)
            } else if p.value < 0 {
                text("TEMPO",x,r.minY-27,12,gray,r.width,true)
                text("0.02%",x,r.minY-12,13,color,r.width,true)
            }
            text(p.label,x,y,26,paper,r.width-12,true)
        case "fxNext","fxTime":
            let unit: String
            switch deck.fxLabel {
            case "SPACE": unit = "SIZE"
            case "CRUSH": unit = "DEPTH"
            default: unit = "BEAT"
            }
            text(p.action=="fxNext" ? "FX" : unit,x-5,y-11,11,gray,r.width-26,true)
            text("›",r.maxX-12,y-12,17,gray,12,true)
            text(p.label,x,y+8,18,p.lit ? amber : paper,r.width-12,true)
        case "pfl":
            disc(r.minX+13,y,5,ink)
            disc(r.minX+13,y,3.5,p.lit ? amber : edge)
            text(p.label,x+6,y,17,p.lit ? amber : paper,r.width-26,true)
        case "pitchCapture","pitchBeats","pitchDemo","pitchStop":
            let tint: Color
            switch p.action {
            case "pitchCapture": tint = amber
            case "pitchStop": tint = channels[1]
            case "pitchDemo": tint = lime
            default: tint = paper
            }
            text(p.label,x,y,14,tint,r.width-9,true)
        case "pad" where deck.pitchSelected:
            let index = Int(p.value)
            text(String(index+1),r.minX+11,r.minY+13,12,p.lit ? ink : next ? amber : gray,12,true)
            if index == deck.pitchReference {
                text("CUE",x+7,r.minY+13,11,p.lit ? ink : next ? amber : paper,32,true)
            } else {
                box(r.minX+21,r.minY+11,r.width-29,next ? 4:2,next ? amber : p.lit ? paper : color,1)
            }
            text(p.label,x,y+6,21,p.lit ? ink : next ? amber : paper,r.width-10,true)
        case "pad","mode","pitchPart":
            if p.lit { box(r.minX+7,r.minY+6,r.width-14,3,color,1) }
            text(p.label,x,y+1,pad ? 21 : 15,p.lit && !pad ? color : paper,r.width-12,true)
        case "stem":
            let gain = deck.stemLevels?[Int(p.value)] ?? 0
            box(r.minX+7,r.minY+6,r.width-14,4,ink,1)
            if p.lit { box(r.minX+7,r.minY+6,(r.width-14)*gain,4,color,1) }
            text(p.label,x,y+3,15,p.lit ? paper : gray.opacity(0.58),r.width-12,true)
        case "stemSolo","instrumental","stemReset":
            let light = p.action == "stemReset" ? color : amber
            disc(r.minX+11,y,4,ink)
            disc(r.minX+11,y,2.7,p.lit ? light : edge)
            text(p.label,x+5,y,14,p.lit ? light : gray,r.width-24,true)
        case "autoPace":
            text("PACE  ▾",x,y-9,11,gray,r.width-10,true)
            text(p.label,x,y+8,15,paper,r.width-8,true)
        case "fullAuto":
            if p.lit {
                box(r.minX+9,r.maxY-11,r.width-18,2,amber,1)
                text("AUTO ON",x,y-2,15,amber,r.width-10,true)
            }else{text(p.label,x,y,14,paper,r.width-8,true)}
        case "launch","takeover": text(p.label,x,y,18,amber,r.width-20,true)
        case "holdPhrase": text(p.label,x,y,15,paper,r.width-12,true)
        case "queueMix":
            if p.lit {
                text("CANCEL",x,y-9,12,paper,r.width-16,true)
                text(p.label,x,y+8,16,amber,r.width-16,true)
            } else {
                text(p.label,x,y,17,paper,r.width-16,true)
            }
        case "mashup": text(p.label,x,y,17,lime,r.width-20,true)
        case "mashupEnd": text(p.label,x,y,18,color,r.width-20,true)
        default:
            if p.lit { box(r.minX+7,y-6,3,12,amber,1) }
            text(p.label,x+(p.lit ? 4 : 0),y,r.width>110 ? 17 : 14,p.lit ? amber : paper,
                 r.width-(p.lit ? 22 : 14))
        }
    }
    private static let brushed: Gradient = {
        let colors = (0...180).map { i -> Color in
            let a = Double(i)*Double.pi/90
            let light = 0.32+0.13*cos(a*4+0.7)+0.06*sin(a*9)+0.035*cos(a*23)
            return Color(white:light)
        }
        return Gradient(colors:colors)
    }()
    func platter(_ p:Part,_ d:PadDeck,_ down:Bool) {
        let x = p.bounds.midX, y = p.bounds.midY, color = channels[p.deck]
        var ctx = g
        ctx.translateBy(x:x,y:y)
        let scale = p.bounds.width/224
        ctx.scaleBy(x:scale,y:scale)
        Painter(g:ctx).record(p.deck,d,down ? amber : color)
    }
    func record(_ i:Int,_ d:PadDeck,_ color:Color) {
        disc(0,2,110,Color(0x535456))
        disc(0,0,110,ink)
        disc(0,0,107,Color(0x090909))
        let rimPath = Path(ellipseIn:CGRect(x:-105,y:-105,width:210,height:210))
        g.fill(rimPath,with:.conicGradient(Self.brushed,center:.zero))
        for radius in [104.0,102,99,93,90] { rim(0,0,radius,.black.opacity(0.44),0.7) }
        for j in 0..<96 {
            let a = Double(j) * .pi/48
            disc(96*sin(a),96*cos(a),j%4==0 ? 2.55 : 1.6,ink)
        }
        disc(0,0,89,ink)
        for j in 0..<17 { rim(0,0,82-Double(j)*1.5,Color(0x252525),0.7) }
        rim(0,0,85,edge,2)
        let progress = d.position / max(1,d.duration)
        if progress > 0 { rim(0,0,85,color,2,-90,-90+360*min(1,progress)) }
        spoke(0,0,d.position * .pi / 0.9,61,82,color,4)
        let stock = Color(RelaySkin.stock), toner = Color(RelaySkin.toner[i]), dark = Color(RelaySkin.ink)
        disc(0,0,57,stock)
        var ctx = g
        ctx.clip(to:Path(ellipseIn:CGRect(x:-56,y:-56,width:112,height:112)))
        let label = Painter(g:ctx)
        for k in 0..<19 {
            var path = Path()
            for n in 0...60 {
                let u = Double(n)*2-60
                let a = i == 0 ? u : -u
                let v = Double(k)*4-72+9*sin(a/19+Double(k)*0.13)
                if n == 0 { path.move(to:CGPoint(x:u,y:v)) }
                else { path.addLine(to:CGPoint(x:u,y:v)) }
            }
            ctx.stroke(path,with:.color(toner),lineWidth:2.2)
        }
        label.box(-57,-21,114,78,stock)
        label.box(-57,20,114,39,toner)
        func clock(_ seconds:Double) -> String {
            let n = Int(max(0,seconds))
            return String(format:"%02d:%02d",n/60,n%60)
        }
        label.text(clock(d.position),0,0,32,dark,112,true)
        label.text("−"+clock(d.duration-d.position),0,33,16,paper,110,true)
        label.disc(0,-32,11,dark)
        label.text(i==0 ? "A":"B",0,-32,15,stock,28,true)
    }
    func dial(_ p:Part,_ value:Double,_ deck:PadDeck,assist:Bool) {
        let fx = p.action=="echo" && deck.beatFX != nil
        let x = p.bounds.midX, y = p.bounds.midY + (fx ? -5 : 7)
        let angle = (p.offset(value)*2-1)*Double.pi*0.75
        let balance = p.action=="phonesMix"
        let output = p.action=="master" || p.action=="phonesLevel" || balance
        let color = output || p.action=="echo" ? amber : channels[p.deck]
        let index = ["high","mid","low","filter"].firstIndex(of:p.action)
        let label = index.flatMap { j in
            deck.dialLabels.flatMap { $0.indices.contains(j) ? $0[j] : nil }
        } ?? p.label
        let inkLabel = index != nil && abs(value)>0.025 ? color : paper
        if !fx { text(label,x,y-46,12,balance && !p.enabled ? gray : inkLabel,p.bounds.width-6,true) }
        if p.action == "phonesLevel" && !p.enabled {
            box(x-40,y-32,80,66,ink,3)
            text("CHOOSE",x,y-18,12,gray,72,true)
            text(assist ? "OUT" : "CUE OUT",x,y+1,17,amber,72,true)
            text("ON MAC",x,y+20,12,gray,72,true)
            return
        }
        var ctx=g
        ctx.translateBy(x:x,y:y)
        if fx { ctx.scaleBy(x:0.88,y:0.88) }
        let dial=Painter(g:ctx)
        for n in -5...5 {
            dial.spoke(0,0,Double(n) * .pi * 0.15,30,35,n==0 && p.enabled ? paper : gray,n==0 ? 3 : 1.5)
        }
        dial.disc(0,3,27,ink)
        dial.disc(0,0,27,Color(0x0b0b0b))
        dial.gradient(CGRect(x:-24,y:-24,width:48,height:48),Color(0x828383),Color(0x303233),24)
        dial.disc(0,0,20,Color(0x292a2b))
        let mark = abs(value)<0.01 ? paper : color
        dial.spoke(0,0,angle,5,25,p.enabled ? mark : gray,4)
        if balance {
            let share = Int((100*value).rounded())
            let readout = share == 0 ? "CUE" : share == 100 ? "MAIN" : "\(share)% MAIN"
            text(p.enabled ? readout : "OFF",x,y+38,12,p.enabled ? paper : gray,92,true)
        } else if p.action == "echo" || output {
            let percentage = output ? value*100 : value
            text(String(format:"%.0f%%",percentage),x,y+(fx ? 34:38),13,output ? paper : channels[p.deck],60,true)
        }
    }
    func fader(_ p:Part,_ value:Double) {
        let r = p.bounds, vertical = p.kind == .vertical
        let a = vertical ? r.midY : r.midX, b = vertical ? r.midX : r.midY
        let left = a-p.travel/2
        for j in 0...16 {
            let offset = left + Double(j)*p.travel/16
            let w = j%4==0 ? 26.0 : 18.0
            let c = j==8 ? paper : gray
            if vertical { box(b-w,offset,w*2,1,c) } else { box(offset,b-w,1,w*2,c) }
        }
        if vertical { box(b-5,left-5,10,p.travel+10,ink,5) }
        else { box(left-5,b-5,p.travel+10,10,ink,5) }
        let v = left + p.travel*p.offset(value)
        let cap = vertical ? CGRect(x:b-29,y:v-16,width:58,height:32) : CGRect(x:v-16,y:b-28,width:32,height:56)
        box(cap.minX,cap.minY+2,cap.width,cap.height,.black,2)
        box(cap.minX,cap.minY,cap.width,cap.height,ink,2)
        gradient(cap.insetBy(dx:1,dy:1),Color(0x767573),Color(0x1c1e1e),1)
        for n in [-11.0,-7,7,11] {
            if vertical { box(b-23,v+n,46,2,ink) } else { box(v+n,b-23,2,46,ink) }
        }
        if vertical { box(b-26,v-2,52,4,paper) } else { box(v-2,b-26,4,52,paper) }
    }
}
