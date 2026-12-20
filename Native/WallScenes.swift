import Foundation

/// Restrict automatic changes to one visual vocabulary without pinning the
/// same scene to both decks. Scene IDs remain stable across the Mac and iPad.
enum SceneGroup:Int,CaseIterable {
    case all,lines,wall,prints,film,three,lasers,musicVideo,rides
    var name:String {
        switch self {
        case .all:return "All scenes"
        case .lines:return "Geometric"
        case .wall:return "Stage lights"
        case .prints:return "Illustrations"
        case .film:return "Cinema"
        case .three:return "Three.js"
        case .lasers:return "Laser shows"
        case .musicVideo:return "Song themes"
        case .rides:return "Rides"
        }
    }
    var range:[Int] {
        switch self {
        case .all:return Array(1..<WallScenes.names.count)
        case .lines:return Array(1...12)
        case .wall:return Array(13...21)
        case .prints:return Array(22...24)
        case .film:return WallScenes.locations
        case .musicVideo:return WallScenes.locations
        case .rides:return [42,43,34,38]
        case .three:return WallScenes.three
        case .lasers:return [32,33,40,41]
        }
    }
}

// Stable IDs are shared by the menu, keyboard, gallery and both sides of a mix.
enum WallScenes {
    static let names = [
        "Auto • follow the mix", "Eclipse", "Cathedral", "Tidal", "Solar Press",
        "Fault Line", "Chladni", "Oscillograph", "Prism", "Afterimage", "Vernier",
        "Trefoil", "Starling", "Billboard", "Driver", "Quicksilver", "Bloom",
        "Vanishing Point", "Blackbox", "Slipstream", "Louver", "Followspot",
        "Pelagic", "Switchyard", "Bias Cut",
        "Sodium Hall", "Helix", "Caldera", "Sounding", "Parallax", "Undercurrent", "Furnace",
        "The Array", "Breakwater", "Night Run", "Sirocco", "Cloud Nine", "Old Growth",
        "Deep Cut", "Kiln", "Iris", "Vault", "Overbank", "Sideways", "Encore", "Cove", "Marigold"
    ]
    static let cinema=Array(25...28)+Array(32...39)+[42,44,45,46]
    static let locations=cinema+[40,41,43]
    static let three=[29,30,31,40,41,43]
    static let wall=Array(13...28)+Array(32...39)+[42,44,45,46]
    static let manualOrder = [0,42,43,44,45,46,32,33,40,41,34,35,36,37,38,39,25,26,27,28,29,30,31] + Array(13...24) + Array(1...12)
    static func nativeScene(_ id:Int)->Int {
        switch id {
        case 29...31:return 25+id-29
        case 40...41:return 32+id-40
        case 43:return 34
        default:return id
        }
    }
    static let tints = [0xff3861,0xff5e14,0xc797ff,0xf8f8ff,0x6bc6ff,0xff2821,0x5be4ff,0xf2ff39,0xffffff,0x55ffe4,0xffad53,0xff9c85,0xff8b36,0xb5e8ff,0xff4425,0x53ebd8,
                        0x57eaff,0x77ffc1,0xff4e77,0xffbc6c,0x9dc9ff,0xb8df84,0xe7f2ff,0xff5923,0xff865d,0xffba63,0xffbc74,0xf8a438]

    // Choose once at a phrase boundary, or once when the handoff is armed.
    // A strong change in bass outranks static loudness. During a transition,
    // the move's rhythm and the incoming spectrum share the decision.
    static func select(_ bands:SIMD3<Double>, previousBass:Double, seed:Double,
                       excluding old:Int, move:Int?=nil, group:SceneGroup = .all) -> Int {
        let spectral:[Int]
        if bands.z>0.082 && bands.z>previousBass*1.25 {
            spectral = [14,16,19,5,18,2,20,8,24]
        } else if bands.y>0.09 && bands.y*6>bands.z*5.8 {
            spectral = [13,15,9,21,7,3,16,12,22,23]
        } else if bands.x>0.045 && bands.x*16>bands.z*5 {
            spectral = [21,20,10,17,4,6,16,12,24]
        } else if bands.z>0.11 {
            spectral = [17,14,5,2,18,20,11,19,8,23]
        } else {
            spectral = [15,17,1,9,3,19,11,13,6,10,22,23]
        }
        let motif:[Int]
        switch move {
        case 1,11,18,26,30: motif = [15,17,3,21,1,22]
        case 3,6,20,34: motif = [14,16,18,5,19]
        case 5,7,8,15,16,19,22,24,25: motif = [19,17,16,11,15]
        case 9,14,28,29,31,33: motif = [13,15,21,9,12,23]
        case 2,4,10,12,17,21,27,32,35: motif = [20,21,18,8,14,24]
        case 36: motif = [32,41,40,26,38]
        default: motif = []
        }
        let film = bands.z > 0.10 ? [25,27,26,25,27,28] : bands.y > 0.07 ? [26,25,28,26,27] : [28,26,25,28,27]
        let live = bands.z>0.105 ? [32,38,39,40,41] : bands.y>0.07 ? [33,34,36,37] : [35,36,37,38]
        var pool = motif + film + spectral + three
        pool += Array(32...39) + live + [42,44,45,46]
        if group != .all {
            pool=pool.filter{group.range.contains($0)}
            // A narrow group can have no matches or only a single recurring
            // motif. Keep the measured favorites weighted but let every
            // choice in the group appear over the course of the set.
            pool+=group.range
        }
        let n = Int((seed-floor(seed))*Double(pool.count)) % pool.count
        for i in 0..<pool.count {
            let next = pool[(n+i)%pool.count]
            if next != old { return next }
        }
        return old
    }
}
