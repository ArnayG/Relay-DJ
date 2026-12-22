import Foundation

// Shared by the iPad companion and the Mac host. Controls use the Mac's
// native domains (rate multiplier, wet percentage, bipolar EQ, linear levels).
struct PadCommand: Codable, Equatable {
    let action: String
    let deck: Int
    let value: Double
    var queueToken: Int? = nil
    var shelf: PadShelf? = nil
    var pickTrack: Int? = nil
    var pickStyle: Int? = nil
    var pickTime: Double? = nil
    var previewOutput: UInt32? = nil
    var stopTrial: Bool? = nil
    var serial: Int? = nil

    // Older controllers can still operate the original keys. A Hold always
    // needs a token and a bar count matching the exact option shown.
    func acceptsQueue(_ current: Int) -> Bool {
        if let queueToken { return queueToken == current }
        return action != "holdPhrase"
    }
    func matchesHold(_ current: Int, bars: Int) -> Bool {
        action == "holdPhrase" && acceptsQueue(current) && (bars == 4 || bars == 8) && value == Double(bars)
    }
}

// One fixed hardware position serves as a key until the Mac arms the
// transition, and as a read-only display during the handoff.
enum PadTiming: Codable, Equatable {
    case checking, ready(Int), held(Int), blocked(String)
    case starts(Double), remaining(Double)

    var label: String {
        switch self {
        case .checking: return "CHECKING…"
        case .ready(let count): return "HOLD +\(count) BARS"
        case .held(let count): return "HELD \(count) BARS"
        case .blocked(let reason): return reason
        case .starts(let seconds): return String(format:"STARTS IN\n%.1f s",max(0,seconds))
        case .remaining(let seconds): return String(format:"REMAINING\n%.1f s",max(0,seconds))
        }
    }
}

/// The Mac supplies the catalog and owns every live setting. Scene IDs
/// remain stable even when the order of the Mac's scene menu changes.
struct PadVisuals: Codable {
    let screen:Bool, scene:Int
    let names:[String], order:[Int]
    let group:String, words:Bool, recognition:Bool, motion:String
    var roman:Bool? = nil
    var projection:Int? = nil
    var ledScreen:Bool? = nil
    var focus:Int? = nil
    var wall:Int? = nil
    var curtain:Bool? = nil
    // Optional capability. Older tablets keep a familiar, valid selection
    // in the wall field when the Mac is using the new output.
    var glass:Bool? = nil
    var selectedWall:Int? {glass==true ? 6:wall}
    var lastWall:Int {glass != nil ? 6:curtain==true ? 5:4}
    var hasLooks:Bool {
        guard let focus,let wall else{return false}
        return hasOutputs && (-1...1).contains(focus) && (0...lastWall).contains(wall)
    }
    var hasOutputs:Bool {
        guard let projection else{return false}
        return (0...2).contains(projection) && ledScreen != nil
    }
    var showing:Bool {screen || ledScreen == true}

    var valid:Bool {
        !names.isEmpty && names.count<=256 && names.indices.contains(scene)
            && order.first==0 && order.count==names.count && Set(order).count==order.count
            && order.allSatisfy { names.indices.contains($0) }
    }

    enum Change:Equatable {
        case screen(Bool), scene(Int), autoGroup, words(Bool), motion, roman(Bool)
        case projection(Int), ledScreen(Bool), focus(Int), wall(Int)
    }

    // Relative moves resolve against the latest state on the Mac, so quick
    // taps between snapshots still advance a scene per press. On/off keys
    // request an absolute setting to make stale double presses harmless.
    func change(_ command:PadCommand) -> Change? {
        let v=command.value
        guard valid,command.deck==0,v.isFinite else {return nil}
        switch command.action {
        case "vjScreen" where v==0 || v==1: return .screen(v==1)
        case "vjLED" where hasOutputs && (v==0 || v==1): return .ledScreen(v==1)
        case "vjProjection" where hasOutputs && (0...2).contains(v) && v.rounded()==v: return .projection(Int(v))
        case "vjFocus" where hasLooks && (-1...1).contains(v) && v.rounded()==v: return .focus(Int(v))
        case "vjWall" where hasLooks && (0...Double(lastWall)).contains(v) && v.rounded()==v: return .wall(Int(v))
        case "vjScene" where v>=0 && v<Double(names.count) && v.rounded()==v: return .scene(Int(v))
        case "vjStep" where v == -1 || v==1:
            guard let current=order.firstIndex(of:scene) else{return nil}
            return .scene(order[(current+Int(v)+order.count)%order.count])
        case "vjAuto" where v==0: return scene==0 ? .autoGroup : .scene(0)
        case "vjWords" where v==0 || v==1: return .words(v==1)
        case "vjRoman" where roman != nil && (v==0 || v==1): return .roman(v==1)
        case "vjMotion" where v==0: return .motion
        default: return nil
        }
    }
}

/// Identifies a single ordered Mac shortlist. Commands return this identity
/// so an old touch can never pick the new occupant of the same slot.
struct PadShelf: Codable, Equatable {
    let version: Int, source: Int, target: Int, page: Int, count: Int
    let back: Bool, more: Bool

    var valid: Bool { (0...1).contains(target) && page > 0 && (0...12).contains(count) }
}

struct PadSuggestion: Codable, Equatable {
    let track: Int, style: Int
    let title: String, artist: String, bpm: String, key: String
    let move: String, reason: String
    let special: Bool, word: Bool
    let at: Double?
}

/// Cue time stays in the source's clock and freezes when playback pauses.
struct PadArm: Codable, Equatable {
    let track: Int, style: Int, at: Double
}

extension PadState {
    // The metadata rides on reliable refreshes. A faster meter frame may
    // overtake the page. Merge only matching data, never older meter values.
    func merging(_ previous: PadState?) -> PadState? {
        let fresh = follows(previous)
        var next = fresh ? self : previous!
        let other = fresh ? previous : self
        guard let shelf = next.shelf, shelf.valid else {
            next.shelf = nil
            next.suggestions = nil
            return fresh ? next : nil
        }
        if next.suggestions?.count != shelf.count { next.suggestions = nil }
        if next.suggestions == nil, other?.shelf == shelf, other?.suggestions?.count == shelf.count {
            next.suggestions = other?.suggestions
            return next
        }
        return fresh ? next : nil
    }

    func secondsToPick(_ at: Double?) -> Double? {
        guard let at, let shelf, shelf.valid, decks.count == 2 else { return nil }
        let live = decks[1-shelf.target]
        let remaining = (at - live.position) / max(0.01, live.tempo)
        return remaining.isFinite ? remaining : nil
    }
    func cueLabel(_ at: Double?) -> String {
        guard let left = secondsToPick(at) else { return "" }
        guard left > 0 else { return "PASSED" }
        let seconds = Int(min(86400, ceil(left)))
        return String(format:"IN %d:%02d",seconds/60,seconds%60)
    }
}

// Raw values are stable on both transports. Omission means an older host.
enum AutoPace: Int, CaseIterable, Codable {
    case fast, medium, nearEnd
    var label:String {
        switch self {
        case .fast:return "Fast"
        case .medium:return "Medium"
        case .nearEnd:return "Near End"
        }
    }
    var seconds:ClosedRange<Double>? {
        switch self {
        case .fast:return 25...40
        case .medium:return 50...75
        case .nearEnd:return nil
        }
    }
    var description:String {
        guard let span=seconds else{return "Last strong phrase before the outro"}
        return "About \(Int(span.lowerBound))–\(Int(span.upperBound)) seconds per song"
    }
}

struct PadState: Codable {
    var wired: Bool? = nil
    var supportsWire: Bool? = nil
    var acknowledged: Int? = nil
    var shelf: PadShelf? = nil
    var suggestions: [PadSuggestion]? = nil
    var pickLock: String? = nil
    var pickPrompt: String? = nil
    var pickArm: PadArm? = nil
    // Only a private headphone output can advertise this control. Sending
    // its identity back prevents a delayed tap from selecting another route.
    var previewOutput: UInt32? = nil
    var trialTrack: Int? = nil
    var recommended: [Int]? = nil
    var decks = [PadDeck(), PadDeck()]
    var cross = 0.0
    var master = 0.45
    var assist = false
    var fullAuto: Bool? = nil
    var autoPace: Int? = nil
    var style = 0
    var styles = [String]()
    var busy = false
    var message = ""
    var launchLabel = "MIX"
    // Older hosts omit these. "Ready" arms the two-deck performance.
    var mashup: String? = nil
    var layering: Bool? = nil
    var queuedMix: String? = nil
    var canQueue: Bool? = nil
    var queueToken: Int? = nil
    var timing: PadTiming? = nil
    var pflAvailable: Bool? = nil
    // New hosts advertise the level even when no private output is selected.
    // Its presence also means the Mac accepts PFL in Assist.
    var phonesLevel: Double? = nil
    // PFL balance in the private output. 0 is entirely cue, 1 entirely
    // master. Hosts without a master feed omit this control.
    var phonesMix: Double? = nil
    var visuals: PadVisuals? = nil
    // Mixed reliable and low-latency snapshots can arrive out of order.
    // Numbering starts over when a different Mac session is established.
    var sequence: Int? = nil

    func follows(_ previous: PadState?) -> Bool {
        guard let sequence, let last = previous?.sequence else { return true }
        return sequence > last
    }
    static func read(_ data: Data) -> PadState? {
        guard data.count < 65_536, let snapshot = try? JSONDecoder().decode(PadState.self,from:data),
              snapshot.decks.count == 2, snapshot.decks.allSatisfy({ (0...864000).contains($0.duration)
                  && abs($0.position) < 864000 }) else { return nil }
        return snapshot
    }
}

struct PadDeck: Codable {
    var title = "No track"
    var bpm = 0.0
    var key = "—"
    var position = 0.0
    var duration = 0.0
    var playing = false
    var vinyl = true
    var slip = false
    var loop = false
    var echo = 0.0
    // The existing amount dial follows the effect selected by the Mac.
    // Earlier hosts omit both fields and keep the single Echo control.
    var fxLabel: String? = nil
    var fxBeat: String? = nil
    var tempo = 1.0
    var volume = 0.85
    var level = 0.0
    var knobs = [Double](repeating: 0, count: 4)
    var mode = 0
    var pads = [Bool](repeating: false, count: 8)
    var keyLock = false
    var dropPad: Int? = nil
    var landingLabel: String? = nil
    // Linear gains in vocal, drum, bass and remaining instrument order.
    var stems: [Double]? = nil
    var stemSolo: Int? = nil
    // Mode 5 is available only on hosts advertising Pitch Play. Note names
    // and the suggested pad order come from the Mac's current key mapping.
    var pitchNames: [String]? = nil
    var pitchReady: Bool? = nil
    var pitchBusy: Bool? = nil
    var pitchKey: String? = nil
    var pitchBeats: Double? = nil
    // Optional so older hosts keep their existing PITCH selector.
    var pitchPart: String? = nil
    var pitchPrinted: Bool? = nil
    var pitchHint: [Int]? = nil
    var pitchNext: Int? = nil
    var pitchReference: Int? = nil
    var pfl: Bool? = nil
    var quantized: Bool? = nil
    var beatIndex: Int? = nil
    var dialLabels: [String]? = nil
}

// sRGB values and faces used by both the AppKit console and SwiftUI controller.
enum RelaySkin {
    static let bg = 0x0c0d0e, console = 0x1d1e20, border = 0x444547, muted = 0xb8b9b5
    static let white = 0xf5f4eb, blue = 0x67bcd9, red = 0xf2756e, mint = 0xa5dc98, gold = 0xffad55
    static let stock = 0xe4dbc4, ink = 0x202423, toner = [0x257c93, 0xc94c32]
    static func face(_ text: String, _ size: Double, mono: Bool = false, black: Bool = false) -> String {
        if mono || (text.uppercased() == text && size < 18) { return "DINAlternate-Bold" }
        if black { return "HelveticaNeue-CondensedBlack" }
        return size > 17 ? "HelveticaNeue-Medium" : "HelveticaNeue"
    }
}

/// Hand-off across two reliable streams. When a transport changes, the pad
/// sends any unacknowledged commands in order before accepting a new gesture.
/// Sequence numbers keep play/pause, pads and LOAD from firing twice.
struct PadCommandOrder {
    private(set) var latest = 0
    mutating func accepts(_ command: PadCommand) -> Bool {
        guard let n = command.serial else { return latest == 0 }
        guard n > latest else { return false }
        latest = n
        return true
    }
}

struct PadOutbox {
    private var serial = 0
    private var pending: [(number:Int,packet:Data)] = []
    var replay: [Data] { pending.map(\.packet) }

    mutating func packet(_ command: PadCommand) -> Data? {
        var numbered = command
        numbered.serial = serial + 1
        guard let bytes = try? JSONEncoder().encode(numbered), bytes.count<512 else { return nil }
        serial += 1
        // A stalled session expires in three seconds. Cap memory independently.
        if pending.count >= 512 { pending.removeFirst() }
        pending.append((serial,bytes))
        return bytes
    }

    mutating func acknowledge(_ n: Int?) {
        guard let n, n<=serial, let first=pending.first, n>=first.number else { return }
        pending.removeFirst(min(pending.count,n-first.number+1))
    }
}
