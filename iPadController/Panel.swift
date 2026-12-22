import Foundation
import CoreGraphics

// One geometry for drawing and hit testing. The entire surface scales as a unit.
struct Part {
    enum Kind { case key, pad, transport, jog, dial, vertical, horizontal }
    let kind: Kind
    let bounds: CGRect
    let action: String
    let deck: Int
    let label: String
    var value = 0.0
    var lit = false
    var enabled = true
    var request: PadCommand? = nil
    var id: String {
        if action == "tempoStep" { return "\(deck)/tempoStep/\(value > 0 ? "+" : "-")" }
        let indexed = kind == .pad || action == "mode" || action == "stem" || action == "stemSolo"
            || action == "pickLoad" || action == "pickHalf" || action == "pickPage" || action == "pickTrial"
            || action == "vjStep" || action == "vjScene" || action == "vjProjection" || action == "visualPage"
            || action == "vjFocus" || action == "vjWall"
        return "\(deck)/\(action)/\(indexed ? Int(value) : 0)"
    }

    func conflicts(with other:Part) -> Bool {
        // A and B switch one cue bus. The three output dials are independent.
        id == other.id || (action == "pfl" && other.action == "pfl")
    }
    func keyPress() -> PadCommand {
        // FX ON keeps the original Echo command for all host versions.
        if action == "echoToggle" { return PadCommand(action:"echo",deck:deck,value:lit ? 0:40) }
        return PadCommand(action:action,deck:deck,value:value)
    }
    func tapReset(after prior:(id:String,time:TimeInterval)?, at now:TimeInterval) -> Double? {
        guard enabled, kind == .dial || kind == .vertical || kind == .horizontal,
              let prior, prior.id == id, (0..<0.35).contains(now-prior.time) else { return nil }
        return resetValue
    }
    var limits: ClosedRange<Double> {
        switch action {
        case "tempo": return 0.8...1.2
        case "echo": return 0...75
        case "high", "mid", "low", "filter": return -1...1
        default: return 0...1
        }
    }
    var resetValue: Double {
        switch action {
        case "tempo": return 1
        case "volume": return 0.85
        case "master": return 0.45
        case "phonesLevel": return 0.35
        case "phonesMix": return 0
        case "cross": return 0.5
        default: return 0
        }
    }
    var travel: Double {
        switch kind {
        case .horizontal: return bounds.width - 40
        case .vertical: return bounds.height - 36
        default: return 240
        }
    }
    var span: Double { limits.upperBound - limits.lowerBound }
    func offset(_ v: Double) -> Double {
        let fraction = max(0, min(1, (v - limits.lowerBound) / span))
        return kind == .vertical && action != "tempo" ? 1 - fraction : fraction
    }
    func dragged(from origin: CGPoint, to point: CGPoint) -> Double {
        let delta = kind == .horizontal ? point.x - origin.x :
            (point.y - origin.y) * (action == "tempo" ? 1 : -1)
        return min(limits.upperBound, max(limits.lowerBound, value + span * delta / travel))
    }
    func contains(_ point: CGPoint) -> Bool {
        guard enabled else { return false }
        if kind != .jog { return bounds.contains(point) }
        return hypot(point.x - bounds.midX, point.y - bounds.midY) <= bounds.width/2
    }
    func turn(from start: CGPoint, to end: CGPoint) -> Double {
        let x = start.x - bounds.midX, y = start.y - bounds.midY
        let u = end.x - bounds.midX, v = end.y - bounds.midY
        if min(hypot(x,y), hypot(u,v)) < 32 || x*u + y*v < 0 { return (u-x)/110 }
        return atan2(x*v-y*u, x*u+y*v)
    }
}

extension PadState {
    var showsPFL: Bool { phonesLevel != nil || phonesMix != nil || (!assist && pflAvailable != nil) }
    var canAdjustPhones: Bool { phonesLevel != nil && pflAvailable == true }
    var canBlendPhones: Bool { phonesMix != nil && pflAvailable == true }

    // A private route or an individual capability can disappear mid-drag.
    // Keep the other knob live when only one capability goes away.
    func lostPhoneControls(from old: PadState) -> [String] {
        var lost = [String]()
        if old.canAdjustPhones && !canAdjustPhones { lost.append("phonesLevel") }
        if old.canBlendPhones && !canBlendPhones { lost.append("phonesMix") }
        return lost
    }
}

extension PadDeck {
    var beatFX: (label:String,beat:String)? {
        guard let fxLabel, !fxLabel.isEmpty, let fxBeat, !fxBeat.isEmpty else { return nil }
        return (fxLabel,fxBeat)
    }
    var stemLevels: [Double]? {
        guard let stems, stems.count == 4, stems.allSatisfy({$0.isFinite}) else { return nil }
        return stems.map { min(1,max(0,$0)) }
    }
    var hasPitchPlay: Bool {
        pitchNames != nil || pitchReady != nil || pitchBusy != nil ||
        pitchKey != nil || pitchBeats != nil || pitchHint != nil
    }
    var pitchSelected: Bool { mode == 5 && hasPitchPlay }
    var pitchPattern: [Int] { (pitchHint ?? []).filter { (0...7).contains($0) } }
    var nextPitchPad: Int? {
        guard pitchSelected, pitchReady == true, pitchBusy != true,
              let pitchNext, (0...7).contains(pitchNext) else { return nil }
        return pitchNext
    }
}

struct Panel {
    enum Page:Equatable {
        case decks, visuals, outputs, looks, scenes(Int), picks(Int,Int,Int)
        var isVisual: Bool {
            switch self { case .visuals,.outputs,.looks,.scenes: return true; default: return false }
        }
    }
    static let pickRows=6
    var pickSide: Int? { if case .picks(let side,_,_) = page { return side }; return nil }
    static let sceneKeys=5
    static let size = CGSize(width: 1200, height: 800)
    // Mirrors the SwiftUI .aspectRatio(..., contentMode: .fit) used by
    // LiveController. Touch locations are local to this centered frame.
    static func fittedSize(in screen: CGSize) -> CGSize {
        let scale=min(screen.width/size.width,screen.height/size.height)
        return CGSize(width:size.width*scale,height:size.height*scale)
    }
    static func localPoint(_ touch: CGPoint, in bounds: CGSize) -> CGPoint {
        CGPoint(x:touch.x*size.width/bounds.width,y:touch.y*size.height/bounds.height)
    }
    let state: PadState
    let page: Page
    var parts = [Part]()
    init(_ s: PadState,page requested:Page = .decks) {
        state = s
        let visuals=s.visuals.flatMap { $0.valid ? $0 : nil }
        let offers = s.assist && s.shelf?.valid == true && s.layering != true
        if case .picks(let side,let n,let half) = requested {
            if offers, let head = s.shelf, side == head.target {
                let last = max(0,head.count-1)/Self.pickRows
                page = .picks(side,head.page,n==head.page ? max(0,min(half,last)) : 0)
            } else { page = .decks }
        } else if let visuals {
            if case .scenes(let i)=requested {
                page = .scenes(max(0,min((visuals.order.count-1)/Self.sceneKeys,i)))
            } else if requested == .outputs && !visuals.hasOutputs {
                page = .visuals
            } else if requested == .looks && !visuals.hasLooks {
                page = visuals.hasOutputs ? .outputs:.visuals
            } else { page=requested }
        } else { page = .decks }
        if let visuals,page.isVisual {
            visualKeys(visuals)
            if s.layering != true && s.assist {
                let name=s.styles.indices.contains(s.style) ? s.styles[s.style]:"Transition"
                add(.key,0,704,6,102,52,"style",name.uppercased())
            }
        } else {
            if offers {
                add(.key,0,12,6,73,52,"disconnect",s.wired == true ? "USB" : "WI-FI")
                add(.key,0,90,6,82,52,"openPicks","PICKS",0,pickSide != nil)
            } else {
                let link = s.supportsWire==true ? (s.wired==true ? "USB  •  DISCONNECT":"WI-FI  •  DISCONNECT") : "DISCONNECT"
                add(.key,0,14,9,visuals==nil ? 227:156,46,"disconnect",link)
            }
            if let visuals {add(.key,0,177,6,64,52,"openVisuals","VJ",0,visuals.showing)}
            if s.assist,let full=s.fullAuto,s.layering != true {
                add(.key,0,248,6,74,52,"assist","ASSIST",0,true)
                add(.key,0,326,6,80,52,"fullAuto","FULL AUTO",full ? 0:1,full)
            } else {
                add(.key,0,258,9,134,46,"assist",s.assist ? "ASSIST ON" : "MANUAL",s.assist ? 0 : 1,s.assist)
            }
        }
        if s.layering == true {
            add(.key,0,712,9,136,46,"mashupEnd","TO  A")
            add(.key,1,856,9,136,46,"mashupEnd","TO  B")
            add(.key,0,1000,9,186,46,"takeover","TAKE OVER")
        } else if s.assist {
            if !page.isVisual {
                if let value=s.autoPace,let pace=AutoPace(rawValue:value),s.fullAuto != nil {
                    add(.key,0,410,6,90,52,"autoPace",pace.label.uppercased(),Double(value))
                    add(.key,0,505,9,49,46,"previous","◀")
                    add(.key,0,557,9,194,46,"style","")
                } else {
                    add(.key,0,410,9,52,46,"previous","◀")
                    add(.key,0,465,9,286,46,"style","")
                }
                add(.key,0,754,9,52,46,"next","▶")
            }
            // Hold the launch key in the same place while the Mac arms a mix.
            let hasMashup = s.mashup != nil || s.layering != nil || s.timing != nil
            if s.canQueue != nil || s.queuedMix != nil {
                let later = s.queuedMix != nil
                if let timing = s.timing {
                    if case .ready(let bars) = timing, later, s.queueToken != nil, !s.busy,
                       bars == 8 || bars == 4 {
                        add(.key,0,822,9,108,46,"holdPhrase",timing.label,Double(bars))
                    } else {
                        add(.key,0,822,9,108,46,"timing",timing.label,enabled:false)
                    }
                } else if hasMashup {
                    add(.key,0,822,9,108,46,"mashup","MASHUP",enabled:s.mashup == "Ready" && !s.busy && !later)
                }
                add(.key,0,hasMashup ? 938:822,9,hasMashup ? 116:178,46,"queueMix",
                    s.queuedMix ?? "MIX LATER",0,later,enabled:later || s.canQueue == true)
                let now = later || s.launchLabel.uppercased().hasPrefix("MIX")
                add(.key,0,hasMashup ? 1062:1008,9,hasMashup ? 124:178,46,"launch",
                    now ? "MIX NOW" : s.launchLabel,0,true)
            } else if hasMashup {
                add(.key,0,822,9,136,46,"mashup","MASHUP",enabled:s.mashup == "Ready" && !s.busy)
                add(.key,0,966,9,220,46,"launch",s.launchLabel,0,true)
            } else {
                add(.key,0,822,9,364,46,"launch",s.launchLabel,0,true)
            }
        }
        add(.dial,0,550,88,100,110,"master","MASTER",s.master)
        if let level = s.phonesLevel {
            add(.dial,0,550,199,100,110,"phonesLevel","PHONES",min(1,max(0,level)),
                enabled:s.canAdjustPhones)
        }
        if let balance = s.phonesMix {
            add(.dial,0,550,s.phonesLevel == nil ? 199 : 310,100,110,"phonesMix","CUE ↔ MAIN",
                min(1,max(0,balance)),enabled:s.canBlendPhones)
        }
        add(.horizontal,0,470,698,260,76,"cross","",s.cross)
        // Keep both platters in place while individual tracks finish prep.
        // A Mac predating the stem protocol still gets its full-size wheels.
        let hasStemBanks = s.layering != nil || s.decks.contains { $0.stemLevels != nil }
        for i in 0...1 {
            let d = s.decks[i], x = Double(i) * 760, ch = Double(i) * 200
            if pickSide == i {
                pickKeys(i,x)
            } else {
                let keys = [("loop","4 LOOP",d.loop),("sync","BEAT SYNC",false),
                            ("keySync","KEY SYNC",false),("keyLock","LOCK",d.keyLock),("slip","SLIP",d.slip)]
                for (j,k) in keys.enumerated() {
                    add(.key,i,x+12+Double(j)*84,151,80,48,k.0,k.1,0,k.2)
                }
                let diameter = hasStemBanks ? 250.0 : 340.0
                let hasFineTempo = hasStemBanks && d.quantized != nil
                let fx = d.beatFX
                let leftBank = hasFineTempo || (hasStemBanks && fx != nil)
                add(.jog,i,x+(leftBank ? 211:180)-diameter/2,hasStemBanks ? 205:209,diameter,diameter,"jog","")
                if hasFineTempo {
                    let q=d.quantized == true
                    add(.key,i,x+12,fx == nil ? 211:207,64,53,"quantize","QUANT",q ? 0:1,q,enabled:d.bpm>0)
                    add(.key,i,x+12,fx == nil ? 306:340,64,fx == nil ? 62:53,"tempoStep","−", -0.0002)
                    add(.key,i,x+12,fx == nil ? 383:399,64,fx == nil ? 62:53,"tempoStep","+", 0.0002)
                }
                if let fx {
                    // Keep the entire jog surface free. Vinyl sits with Quantize,
                    // leaving a single column for selection, timing, amount and on.
                    let dy:Double=hasStemBanks ? 0:83
                    add(.key,i,x+(hasStemBanks ? 12:355),hasStemBanks ? 266:218,hasStemBanks ? 64:72,
                        53,"vinyl",d.vinyl ? "VINYL":"CD",0,d.vinyl)
                    add(.key,i,x+355,207+dy,72,53,"fxNext",fx.label,0,d.echo>0)
                    add(.key,i,x+355,266+dy,72,53,"fxTime",fx.beat)
                    add(.dial,i,x+354,320+dy,74,78,"echo","",d.echo)
                    add(.key,i,x+355,399+dy,72,53,"echoToggle","FX ON",0,d.echo>0)
                } else {
                    add(.key,i,x+355,hasStemBanks ? 211:226,72,51,"vinyl",d.vinyl ? "VINYL" : "CD",0,d.vinyl)
                    add(.dial,i,x+354,hasStemBanks ? 270:309,74,111,"echo","ECHO",d.echo)
                    add(.key,i,x+355,hasStemBanks ? 394:452,72,51,"echoToggle","FX ON",0,d.echo > 0)
                }
                if hasStemBanks { stemBank(i,x,d) }
                var modes = ["CUE","JUMP","LOOP","ROLL","C-LOOP"]
                if d.hasPitchPlay { modes.append("PITCH") }
                let step = 420.0 / Double(modes.count)
                for (j,n) in modes.enumerated() {
                    if j == 5, d.pitchSelected, let voice=d.pitchPart, ["riff","bass"].contains(voice) {
                        add(.key,i,x+12+Double(j)*step,558,step-4,48,"pitchPart",
                            voice.uppercased()+" ›",voice=="riff" ? 1:0,true,
                            enabled:d.pitchBusy != true && d.pitchPrinted != true)
                    } else {
                        add(.key,i,x+12+Double(j)*step,558,step-4,48,"mode",n,Double(j),d.mode==j)
                    }
                }
                add(.transport,i,x+10,615,80,80,"cue","CUE")
                add(.transport,i,x+10,701,80,80,"play","▶ Ⅱ",0,d.playing)
                performancePads(i,x,d)
                add(.vertical,i,x+354,641,74,143,"tempo","",d.tempo)
            }
            for (j,k) in ["high","mid","low","filter"].enumerated() {
                let v = d.knobs.indices.contains(j) ? d.knobs[j] : 0
                add(.dial,i,451+ch,72+Double(j)*99,98,99,k,k.uppercased(),v)
            }
            if s.showsPFL {
                let ready = s.pflAvailable == true
                add(.key,i,455+ch,475,90,53,"pfl",i==0 ? "PFL A" : "PFL B",0,ready && d.pfl==true,
                    enabled:ready)
                add(.vertical,i,453+ch,532,94,146,"volume","",d.volume)
            } else {
                add(.vertical,i,453+ch,483,94,195,"volume","",d.volume)
            }
        }
    }
    // Tuck the list over the idle transport. The on-air deck, both channel
    // strips, crossfader and the launch keys remain live while browsing.
    private mutating func pickKeys(_ i: Int, _ x: Double) {
        guard let head = state.shelf, case .picks(_,_,let half) = page else { return }
        let ready = state.pickLock == nil && !state.decks[i].playing && !state.busy
        let rows = state.suggestions ?? []
        let start = half * Self.pickRows
        if let arm = state.pickArm, ready, state.queueToken != nil,
           let left = state.secondsToPick(arm.at), left > 0 {
            add(.key,i,x+276,151,152,55,"pickArm","ARM " + state.cueLabel(arm.at),0,true)
            parts[parts.count-1].request = PadCommand(action:"pickArm",deck:i,value:0,
                queueToken:state.queueToken,shelf:head,pickTrack:arm.track,pickStyle:arm.style,pickTime:arm.at)
        }
        if rows.count == head.count {
            for (index,item) in rows.enumerated().dropFirst(start).prefix(Self.pickRows) {
                let value = Double(index)
                let live = (state.secondsToPick(item.at) ?? 1) > 0
                let y=213+Double(index-start)*84
                add(.key,i,x+12,y,state.previewOutput == nil ? 416:348,82,"pickLoad",item.title,value,
                    enabled:ready && live)
                parts[parts.count-1].request = PadCommand(action:"pickLoad",deck:i,value:value,
                    shelf:head,pickTrack:item.track,pickStyle:item.style,pickTime:item.at)
                if let output=state.previewOutput {
                    let playing=state.trialTrack==item.track
                    add(.key,i,x+364,y,64,82,"pickTrial",playing ? "STOP":"CUE",value,playing,
                        enabled:ready && (playing || live))
                    parts[parts.count-1].request = PadCommand(action:"pickTrial",deck:i,value:value,
                        shelf:head,pickTrack:item.track,pickStyle:item.style,pickTime:item.at,
                        previewOutput:output,stopTrial:playing)
                }
            }
        }
        func destinationLabel(_ next: Bool, _ local: Bool) -> String {
            if next { return local ? "NEXT  ›" : "NEW PICKS  ›" }
            return local ? "‹  PREV" : "‹  BACK"
        }
        for step in [-1,1] {
            let next = step > 0
            let local = next ? (half+1)*Self.pickRows < head.count : half>0
            let enabled = local || (ready && (next ? head.more : head.back))
            add(.key,i,x+(next ? 284:12),725,144,56,local ? "pickHalf":"pickPage",
                destinationLabel(next,local),Double(step),enabled:enabled)
            parts[parts.count-1].request = PadCommand(action:local ? "pickHalf":"pickPage",
                deck:i,value:Double(step),shelf:head)
        }
        add(.key,i,x+162,725,116,56,"closePicks","DECK " + (i==0 ? "A":"B"))
    }

    // These keys only swap the left end of the top rail. The transport,
    // pads, mixer, hold, takeover and launch controls never move.
    private mutating func visualKeys(_ v:PadVisuals) {
        func button(_ x:Double,_ w:Double,_ action:String,_ label:String,
                    _ value:Double=0,_ lit:Bool=false,_ enabled:Bool=true){
            add(.key,0,x,6,w,52,action,label,value,lit,enabled:enabled)
        }
        if page == .looks,let focus=v.focus,let wall=v.selectedWall {
            button(14,64,"openOutputs","BACK")
            let spacing=v.lastWall==6 ? 61.0:79.0
            for (index,name) in ["CLEAR","DREAM","SOFT"].enumerated() {
                button(84+Double(index)*spacing,spacing-6,"vjFocus",name,Double(index-1),focus==index-1)
            }
            let bank=["AUTO","MATRIX","THREAD","GANTRY","ECLIPSE","CURTAIN","GLASS"].prefix(v.lastWall+1)
            let start=90+spacing*3
            let width=(702-start)/Double(bank.count)
            for (index,name) in bank.enumerated() {
                button(start+Double(index)*width,width-6,"vjWall",name,Double(index),wall==index)
            }
        } else if page == .outputs,let led=v.ledScreen {
            button(14,64,"openVisuals","OUTPUT")
            let width:Double=v.hasLooks ? 108:124
            for (index,name) in ["VIDEO + LED","FOLLOW VIDEO","LYRIC LED"].enumerated() {
                button(84+Double(index)*width,width-6,"vjProjection",name,Double(index),v.projection==index)
            }
            button(v.hasLooks ? 408:456,v.hasLooks ? 88:114,"vjScreen",v.screen ? "ON":"OFF",v.screen ? 0:1,v.screen)
            button(v.hasLooks ? 502:576,v.hasLooks ? 88:120,"vjLED",led ? "ON":"OFF",led ? 0:1,led)
            if v.hasLooks {button(596,100,"openLooks","LOOKS")}
        } else if case .scenes(let bank)=page {
            let count=(v.order.count+Self.sceneKeys-1)/Self.sceneKeys
            button(14,64,"openVisuals","\(bank+1)  /  \(count)",0,v.screen)
            button(84,52,"visualPage","◀",-1,false,count>1)
            for (offset,id) in v.order.dropFirst(bank*Self.sceneKeys).prefix(Self.sceneKeys).enumerated() {
                button(142+Double(offset)*100,94,"vjScene",id==0 ? "AUTO" : v.names[id],Double(id),v.scene==id)
            }
            button(642,54,"visualPage","▶",1,false,count>1)
        } else {
            button(14,60,"returnDJ","‹  DJ")
            if v.hasOutputs,let led=v.ledScreen {
                let output=v.screen ? (led ? "BOTH":"MAIN") : (led ? "LED":"OFF")
                button(80,64,"openOutputs",output,0,v.showing)
            } else {
                button(80,64,"vjScreen",v.screen ? "ON":"OFF",v.screen ? 0:1,v.screen)
            }
            button(150,52,"vjStep","◀",-1)
            button(208,108,"sceneBank",v.scene==0 ? "AUTO":v.names[v.scene])
            button(322,52,"vjStep","▶",1)
            button(380,94,"vjAuto",v.group,0,v.scene==0)
            button(480,62,"vjWords",v.words ? (v.recognition ? "ALL":"TIMED"):"OFF",v.words ? 0:1,v.words)
            if let roman=v.roman {
                button(548,67,"vjRoman",roman ? "LATIN":"ORIG",roman ? 0:1,roman)
                button(621,75,"vjMotion",v.motion)
            } else {button(548,148,"vjMotion",v.motion)}
        }
    }

    func destination(_ button:Part)->Page? {
        guard button.enabled else { return nil }
        if let head = state.shelf, head.valid {
            switch button.action {
            case "openPicks": return pickSide == nil ? .picks(head.target,head.page,0) : .decks
            case "closePicks": return .decks
            case "pickHalf":
                guard case .picks(_,_,let half) = page, button.request?.shelf == head else { return nil }
                return .picks(head.target,head.page,half+Int(button.value))
            default: break
            }
        }
        guard let visuals=state.visuals else{return nil}
        switch button.action {
        case "openVisuals": return .visuals
        case "openOutputs" where visuals.hasOutputs: return .outputs
        case "openLooks" where visuals.hasLooks: return .looks
        case "returnDJ": return .decks
        case "sceneBank":
            return .scenes((visuals.order.firstIndex(of:visuals.scene) ?? 0)/Self.sceneKeys)
        case "visualPage":
            guard case .scenes(let i)=page else{return nil}
            let count=(visuals.order.count+Self.sceneKeys-1)/Self.sceneKeys
            guard count>0 else{return nil}
            return .scenes((i+Int(button.value)+count)%count)
        default: return nil
        }
    }
    private mutating func performancePads(_ i:Int,_ x:Double,_ d:PadDeck) {
        let pitch = d.pitchSelected
        let busy = d.pitchBusy == true
        let printed = d.pitchPrinted == true
        let ready = d.pitchReady == true && !busy && !printed
        let names: [String]
        if pitch {
            let beats = [0.5,1,2,4]
            let index = beats.firstIndex(of:d.pitchBeats ?? 1) ?? 1
            let label = ["½ BEAT","1 BEAT","2 BEATS","4 BEATS"][index]
            let next = beats[(index+1) % beats.count]
            add(.key,i,x+96,615,59,45,"pitchCapture",printed ? "AUTO":busy ? "WAIT" : "CAPTURE",enabled:!busy && !printed)
            add(.key,i,x+159,615,59,45,"pitchBeats",label,next,enabled:!busy && !printed)
            add(.key,i,x+222,615,59,45,"pitchDemo","DEMO",enabled:ready && !d.pitchPattern.isEmpty)
            add(.key,i,x+285,615,59,45,"pitchStop","STOP",enabled:!printed && (ready || busy))
            names = d.pitchNames ?? []
        } else {
            let options = [
                ["1","2","3","4","5","6","7","8"],
                ["−1","−4","−8","−16","+1","+4","+8","+16"],
                ["¼","½","1","2","4","8","16","32"],
                ["1/32","1/16","⅛","¼","½","1","2","4"]
            ]
            names = options[0...3 ~= d.mode ? d.mode : 0]
        }
        for j in 0...7 {
            let lit = d.pads.indices.contains(j) && d.pads[j]
            let note = names.indices.contains(j) && !names[j].isEmpty ? names[j] : String(j+1)
            let name = d.mode == 0 && d.dropPad == j ? (d.landingLabel ?? "DROP") : note
            let y = pitch ? 664+Double(j/4)*60 : 618+Double(j/4)*84
            add(.pad,i,x+96+Double(j%4)*63,y,59,pitch ? 56:76,"pad",name,Double(j),lit,
                enabled:!pitch || ready)
        }
    }
    private mutating func stemBank(_ i:Int,_ x:Double,_ deck:PadDeck) {
        let levels = deck.stemLevels
        let solo = deck.stemSolo
        let available = levels != nil
        for (j,name) in ["VOCALS","DRUMS","BASS","INSTR."].enumerated() {
            let column = x+12+Double(j)*84
            add(.key,i,column,458,80,46,"stem",name,Double(j),(levels?[j] ?? 0) > 0.01,enabled:available)
            add(.key,i,column,507,80,46,"stemSolo","SOLO",Double(j),solo == j,enabled:available)
        }
        let noVocal = levels.map { $0[0] <= 0.01 && $0.dropFirst().allSatisfy { $0 >= 0.99 } } ?? false
        let full = levels?.allSatisfy { $0 >= 0.99 } ?? false
        add(.key,i,x+348,458,80,46,"instrumental","NO VOX",0,noVocal,enabled:available)
        add(.key,i,x+348,507,80,46,"stemReset","FULL MIX",0,full,enabled:available)
    }
    private mutating func add(_ kind: Part.Kind, _ i: Int, _ x: Double, _ y: Double,
                               _ w: Double, _ h: Double, _ action: String, _ name: String,
                               _ value: Double = 0, _ lit: Bool = false, enabled: Bool = true) {
        parts.append(Part(kind:kind, bounds:CGRect(x:x,y:y,width:w,height:h), action:action,
                          deck:i, label:name, value:value, lit:lit, enabled:enabled))
    }
}
