import SwiftUI

// UIKit supplies independent finger IDs, including cancellation when a system
// gesture interrupts a roll or cue. Track every contact until its own release.
struct TouchLayer: UIViewRepresentable {
    let panel: Panel
    @Binding var pressed: [String:Double]
    @Binding var motions: [String:KeyMotion]
    let send: (PadCommand) -> Void
    let disconnect: () -> Void
    let chooseStyle: () -> Void
    let choosePace: () -> Void
    let showPage: (Panel.Page) -> Void

    func makeUIView(context: Context) -> TouchSurface {
        let v = TouchSurface()
        v.isMultipleTouchEnabled = true
        v.backgroundColor = .clear
        return v
    }
    func updateUIView(_ v:TouchSurface, context:Context) { v.surface = self }
}

final class TouchSurface: UIView {
    struct Contact {
        var part: Part
        var origin: CGPoint
        var previous: CGPoint
        var angle = 0.0
        var lastSent = 0.0
    }
    var surface: TouchLayer! {
        didSet {
            guard let oldValue else { return }
            let lost = surface.panel.state.lostPhoneControls(from:oldValue.panel.state)
            guard !lost.isEmpty else { return }
            // Losing the private output ends any outstanding phones gesture.
            // Require a fresh touch when the Mac makes it available again.
            if let lastTap, oldValue.panel.parts.contains(where: {
                lost.contains($0.action) && $0.id == lastTap.id
            }) { self.lastTap = nil }
            for (touch,contact) in held where lost.contains(contact.part.action) {
                held[touch] = nil
                let id = contact.part.id
                // Avoid mutating SwiftUI state inside updateUIView.
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.held.values.contains(where: { $0.part.id == id }) else { return }
                    self.surface.pressed[id] = nil
                }
            }
        }
    }
    private var held = [UITouch: Contact]()
    private var lastTap: (id:String, time:TimeInterval)?
    private func point(_ t:UITouch) -> CGPoint {
        Panel.localPoint(t.location(in:self),in:bounds.size)
    }
    private func send(_ p:Part,_ action:String,_ value:Double=0) {
        surface.send(PadCommand(action:action,deck:p.deck,value:value))
    }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent?) {
        for t in touches {
            let start = point(t), s = surface.panel.state
            guard let p = surface.panel.parts.first(where:{$0.contains(start)}),
                  !held.values.contains(where:{$0.part.conflicts(with:p)}) else { continue }
            var contact = Contact(part:p,origin:start,previous:start)
            switch p.action {
            case "cue": send(p,"cue",1)
            case "jog": send(p,"jogStart")
            case "holdPhrase","queueMix","mashup","launch":
                surface.send(PadCommand(action:p.action,deck:p.deck,value:p.value,queueToken:s.queueToken))
            case "next","previous":
                if !s.styles.isEmpty {
                    let n = s.styles.count
                    send(p,"style",Double((s.style+n+(p.action=="next" ? 1 : -1))%n))
                }
            case "fullAuto", "autoPace", "openPicks", "closePicks", "pickHalf", "pickPage", "pickLoad", "pickTrial", "pickArm",
                 "disconnect", "style", "openVisuals", "returnDJ", "sceneBank", "visualPage",
                 "openOutputs", "openLooks", "vjProjection", "vjFocus", "vjWall", "vjScreen", "vjLED": break
            default:
                if p.kind == .dial || p.kind == .vertical || p.kind == .horizontal {
                    if let reset = p.tapReset(after:lastTap,at:t.timestamp) {
                        send(p,p.action,reset)
                        contact.part.value = reset
                        lastTap = nil
                    }
                } else { surface.send(p.keyPress()) }
            }
            held[t] = contact
            surface.pressed[p.id] = contact.part.value
            if p.kind == .key || p.kind == .pad || p.kind == .transport {
                surface.motions[p.id] = KeyMotion()
            }
        }
    }
    private func move(_ t:UITouch, final:Bool) {
        guard var c = held[t] else { return }
        let p = c.part, at = point(t)
        let due = final || t.timestamp - c.lastSent >= 1.0/60
        switch p.kind {
        case .jog:
            c.angle += p.turn(from:c.previous,to:at)
            if due { send(p,"jog",c.angle) }
        case .vertical,.horizontal,.dial:
            // A tap should leave the current mix alone. A second tap restores
            // the default in touchesBegan, without a stale position on release.
            if c.previous == c.origin && hypot(at.x-c.origin.x,at.y-c.origin.y) < 2 { return }
            let v = p.dragged(from:c.origin,to:at)
            if due { send(p,p.action,v) }
            surface.pressed[p.id] = v
        default: return
        }
        if due { c.lastSent = t.timestamp }
        c.previous = at
        held[t] = c
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent?) {
        for t in touches { move(t,final:false) }
    }
    private func finish(_ touches:Set<UITouch>, cancelled:Bool) {
        for t in touches {
            if !cancelled { move(t,final:true) }
            guard let c = held.removeValue(forKey:t) else { continue }
            let p = c.part
            surface.pressed[p.id] = nil
            if surface.motions[p.id] != nil {
                let now = Date.timeIntervalSinceReferenceDate
                surface.motions[p.id]?.end = now
                DispatchQueue.main.asyncAfter(deadline:.now()+0.28) { [weak self] in
                    guard let self, self.surface.motions[p.id]?.end == now else { return }
                    self.surface.motions[p.id] = nil
                }
            }
            switch p.action {
            case "jog": send(p,"jogEnd",c.angle)
            case "pad": send(p,"padUp",p.value)
            case "cue": send(p,"cue",0)
            case "fullAuto", "autoPace", "openPicks", "closePicks", "pickHalf", "pickPage", "pickLoad", "pickTrial", "pickArm",
                 "disconnect", "style", "openVisuals", "returnDJ", "sceneBank", "visualPage",
                 "openOutputs", "openLooks", "vjProjection", "vjFocus", "vjWall", "vjScreen", "vjLED":
                // Slide off to cancel a window change. A second finger may
                // have switched pages while the first was held.
                guard !cancelled,p.contains(point(t)),
                      surface.panel.parts.contains(where: {
                        $0.id==p.id && $0.request==p.request && $0.contains(point(t))
                      }) else {continue}
                if p.action=="fullAuto" {
                    // A fresh tap commits on release. A slide off the key,
                    // or a change made on the Mac during the touch, cancels it.
                    if surface.panel.state.fullAuto == p.lit {surface.send(p.keyPress())}
                    continue
                }
                if let page=surface.panel.destination(p) {
                    // Do not hide a deck underneath another finger's cue or jog.
                    if case .picks(let side,_,_) = page,
                       held.values.contains(where:{ $0.part.deck==side && $0.part.bounds.minY>=148 &&
                           (side==0 ? $0.part.bounds.maxX<=440 : $0.part.bounds.minX>=760) }) { continue }
                    surface.showPage(page)
                }
                else if let request=p.request, request.action != "pickHalf" {surface.send(request)}
                else if p.action=="disconnect" {surface.disconnect()}
                else if p.action=="style" {surface.chooseStyle()}
                else if p.action=="autoPace" {surface.choosePace()}
                else if ["vjScreen","vjLED","vjProjection","vjFocus","vjWall"].contains(p.action) {surface.send(p.keyPress())}
            default:
                if !cancelled && hypot(c.origin.x-c.previous.x,c.origin.y-c.previous.y) < 6 {
                    lastTap = (p.id,t.timestamp)
                }
            }
        }
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent?) { finish(touches,cancelled:false) }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent?) { finish(touches,cancelled:true) }
}
