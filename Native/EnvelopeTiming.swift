import Foundation

/// Times in the two original songs, independent of the UI clock, pitch and
/// render tail. For a roll or stop the first edit to the dry voice matters,
/// not the later kick where the mix completes. A non-stem EQ can only
/// approximate a singer's level. These are design targets for the planner.
enum EnvelopeTiming {
    static func voiceOut(_ edit:Edit)->Double {
        if let echo=edit.wordEcho {return (echo.tail.release-edit.start)/edit.a.beat}
        if edit.tunak {return TunakPivot.vocalOut(edit)}
        return voiceOut(edit.kind,beats:edit.beats,turn:splitMove(edit.kind) ? edit.singerTurn ?? StemPhrasing(edit).voiceTurn:nil,
                 period:edit.bassMatch?.period,pivotStart:edit.pivot?.start)
    }

    static func voiceIn(_ edit:Edit)->Double {
        if edit.tunak {return TunakPivot.response-16}
        return voiceIn(edit.kind,beats:edit.beats,turn:splitMove(edit.kind) ? edit.singerTurn ?? StemPhrasing(edit).voiceTurn:nil)
    }

    /// Outgoing source beats after the first downbeat of the gesture.
    static func voiceOut(_ kind:Int,beats:Double,turn:Double?=nil,period:Int?=nil,
                         pivotStart:Double?=nil)->Double {
        let middle=beats*0.5
        switch kind {
        case 1:return beats*0.26                         // live echo
        case 4,36:return 4                               // first full-bar reply
        case 5:return 3                                  // one pass before repeat
        case 6:return 2                                  // incoming tease
        case 7,24:return 2                               // brake or pullback
        case 8:return 6                                  // reverse build
        case 9:return beats                              // partner word
        case 11:return beats*0.43
        case 12:return beats*0.46
        case 13:return beats*0.215                       // first fake-out
        case 14:return beats*0.375
        case 15:return beats*0.52
        case 16:return Double(period ?? 2)
        case 18:return beats-0.31
        case 19:return beats>=16 ? (pivotStart ?? 4)-1:2
        case 20:return beats*0.74                        // original lead over B's bass
        case 21:return 1.5                               // first offbeat jab
        case 22:return middle-0.45
        case 25:return beats>=16 ? 3:2
        case 26:return 2.95
        case 27:return 4
        case 28:return beats-0.29
        case 29:return 1.88
        case 30:return beats-0.15
        case 31:return 1
        case 32...35:
            let at=turn ?? (kind==32 ? 4:kind==33 ? -4:0)
            return middle+clamp(at,-middle+1,middle*0.63)-0.065
        default:return middle
        }
    }

    /// Incoming source beats relative to edit.hit. For desk moves there
    /// is no edit.hit and the offset starts at the incoming live cue.
    static func voiceIn(_ kind:Int,beats:Double,turn:Double?=nil)->Double {
        switch kind {
        case 0,2:return beats*0.5
        case 1:return beats*0.26
        case 10...15:return voiceOut(kind,beats:beats)
        case 4,31:return voiceOut(kind,beats:beats)-beats
        case 28:return -0.16
        case 32...35:return voiceOut(kind,beats:beats,turn:turn)+0.080-beats
        case 3,17,20,22,23:return voiceOut(kind,beats:beats)-beats
        case 21:return -beats*0.5                        // first sustained phrase
        default:return 0                                 // native landing, or teaser at hit
        }
    }
}
