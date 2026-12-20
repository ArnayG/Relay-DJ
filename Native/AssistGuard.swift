import Foundation

// A live EQ exchange runs each source through its existing stem rack. Printed
// edits, loop banks and even the offline preview of an EQ exchange instead
// read original PCM. Split moves and Mashup take ownership of all four lanes.
enum AssistRoute {
    case move(Int), mashup, preview
    static let minimumLevel=0.032

    var needsAll:Bool {
        switch self {
        case .move(let kind):
            return renderedMove(kind) && (!liveExchange(kind) || splitMove(kind))
        case .mashup,.preview:return true
        }
    }
}

extension Deck {
    // Once a strip has qualified, temporary automation must not turn that
    // same strip into a guard failure. Callers still cap this at its trim.
    var assistFloor:Double {
        let peak=stems.values.max() ?? 0
        return peak>0 ? (AssistRoute.minimumLevel/peak).nextUp:1
    }
}

extension Booth {
    var customStems:Bool {decks.contains{$0.stems.changed}}

    // Read the user's channel control, not programGain (a good receiving
    // channel is normally silent behind the crossfader). A deck headphone
    // preview remains independent of the channel fader and of these checks.
    func assistIssue(to:Int,route:AssistRoute)->String? {
        let name=to==0 ? "A":"B"
        if case .preview=route {
            // Listen renders a new stereo clip, so still check the masks.
        } else {
            let target=decks[to]
            // At this point the target will have to carry the room by itself.
            // Ignore the crossfader position, but catch a signal left below
            // −30 dB. The manual mixer and PFL remain fully independent.
            guard target.volume>=AssistRoute.minimumLevel else{return "Raise \(name) channel fader before mixing"}
            // The rack quantizes each gain to 16 bits before playback.
            let maximum=target.stems.values.max() ?? 0
            guard maximum*65535>=0.5 else {
                return "All \(name) stems muted • enable a part"
            }
            guard maximum*target.volume>=AssistRoute.minimumLevel else{return "Raise \(name) stems before mixing"}
            if case .mashup=route,decks[1-to].volume<AssistRoute.minimumLevel {
                return "Raise \(to==0 ? "B":"A") channel fader before Mashup"
            }
        }
        if route.needsAll,customStems {
            let side=decks[0].stems.changed ? (decks[1].stems.changed ? "A + B":"A"):"B"
            return "Press ALL on \(side) or use Blend to keep stem settings"
        }
        return nil
    }

    @discardableResult
    func allowAssist(to:Int,route:AssistRoute)->Bool {
        guard let issue=assistIssue(to:to,route:route) else{return true}
        message=issue
        return false
    }

    // Hand back the live deck instead of repeatedly trying an unsafe set
    // transition or automatically skipping to a muted channel.
    func allowSetHandoff(to:Int,kind:Int)->Bool {
        guard let issue=assistIssue(to:to,route:.move(kind)) else{return true}
        takeOver()
        setStatus=issue;message=issue
        return false
    }
}
