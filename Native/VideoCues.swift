import AppKit

/// A recording chooses an authored film, a locally measured cut or a
/// general scene. Only the native worker can open private source media.
struct VideoCue:Decodable {
    let scenes:[Int],colors:[Int]
    let proof,rig,air,seed,hook:Int
    // Negative film IDs are private to one recording, outside the scene bank.
    var film:Int?=nil
    var printStock:Int?=nil
    func forCut(_ duration:Double?)->Self {
        if film == -7 {
            if let duration,abs(duration-288.9)<0.15,DakitiFootage.holiInstalled {return self}
            var fallback=self;fallback.film=nil;return fallback
        }
        if film == -6 {
            if let duration,abs(duration-303.13)<0.15,DakitiFootage.tunakInstalled {return self}
            var fallback=self;fallback.film=nil;return fallback
        }
        guard film == -5 else{return self}
        if let duration,abs(duration-205.09)<1.5 {return self}
        var fallback=self;fallback.film=nil
        return fallback
    }
    static let catalog:[String:VideoCue] = {
        guard let url=Bundle.main.url(forResource:"cues",withExtension:"json",subdirectory:"Projector"),
              let packed=decodeLocal([String:VideoCue].self,at:url) else{return [:]}
        return packed.filter { row in
            let cue=row.value
            guard cue.film == nil || (row.key=="e203f43506fcd0c4daba5985" && cue.film == -7) || (row.key=="ac74e48084e7ad11b156398c" && cue.film == -5) || (row.key=="9524ff5b8718399743cbdf39" && cue.film == -6) else{return false}
            return cue.scenes.count<=2 && Set(cue.scenes).count==cue.scenes.count &&
                cue.scenes.allSatisfy{WallScenes.locations.contains($0)} &&
                cue.colors.count==3 && cue.colors.allSatisfy{(0...0xffffff).contains($0)} &&
                (1...3).contains(cue.proof) && (0...5).contains(cue.rig) &&
                (0...8).contains(cue.air) && (0...0xffffff).contains(cue.seed) &&
                (cue.scenes.isEmpty ? cue.hook==0 : cue.scenes.indices.contains(cue.hook))
        }
    }()
    static func lookup(_ song:SongIdentity)->VideoCue? {
        catalog[String(TrackAnalysis.hash(song.record).prefix(24))]
    }
    static func resolve(_ track: Track, duration: Double?) -> VideoCue {
        var cue = (lookup(track.song) ?? audio(track)).forCut(duration)
        if cue.film == nil, let cut = FilmLibrary.shared.film(track,duration:duration) {
            cue.film = cut.scene
            cue.printStock = cue.treatment(for:track,cut:cut)
        }
        return cue
    }
    // Choose the optical process once per edition. The shader is driven
    // by the actual shot meter and focal planes, not a random preset timer.
    private func treatment(for track:Track,cut:LibraryFilm)->Int {
        if cut.panoramaSource=="Nk8C9FdCdJQ" {return 8}
        if cut.videoID=="CTVJTt-Gfx8",cut.printedWords {return 6}
        if cut.videoID=="lRVTVB94zTg",cut.printedWords {return 7}
        switch track.song.record {
        case "badbunny|meportobonito","tyla|water","donomar|danzakuduro":return 1
        case "akon|chammakchallo","alisethi|pasoori","alishachinai|kajrare",
             "shankarmahadevan|desigirl","badbunny|baileinolvidable":return 2
        case "kendricklamar|notlikeus","apdhillon|excuses","franzferdinand|takemeout":return 3
        case "bennydayal|badtameezdil","badshah|players","avicii|levels",
             "djsnake|turndownforwhat","ladygaga|pokerface":return 4
        case "rihanna|wefoundlove","cleanbandit|ratherbe":return 5
        default:break
        }
        let genres=track.classifications ?? []
        let focused=Double(cut.focused)/Double(max(1,cut.frameCount))
        if genres.contains("Hindi + Punjabi") && focused>0.38 {return 2}
        if genres.contains("Reggaeton") || genres.contains("Latin") {return 1}
        if genres.contains("Hip-Hop") && focused<0.58 {return 3}
        if Double(cut.shots)>cut.duration*0.54,track.bpm>114 {return 4}
        if focused>0.54 || cut.shots<42 {return 5}
        return 0
    }
    static func supports(_ group:SceneGroup)->Bool {group == .film || group == .musicVideo || group == .all}
    var basis:String {
        if let film, film <= -100 {
            let stocks=["Negative","Water glass","Gold leaf","Silver","Prism","Afterimage",
                        "Sun print","Starlight","Shoreline"]
            let kind=FilmLibrary.shared.scene(film)?.sourceKind ?? "Music video"
            return kind+" · "+stocks[min(stocks.count-1,max(0,printStock ?? 0))]
        }
        if film == -7 {return "Music video · Gulal"}
        if film == -6 {return "Music video · Ember"}
        if film != nil {return DakitiFootage.installed ? "Music video · Dream" : "Generated film"}
        switch proof {
        case 2:return "Sampled frame"
        case 3:return "Cover artwork"
        case 1:return "Written description"
        default:return "Audio only"
        }
    }
    // New imports have an immediate show of their own while a visual
    // reference is unknown. Never label a sound-led show as researched.
    static func audio(_ t:Track)->Self {
        let hash=TrackAnalysis.hash(t.song.record)
        let seed=Int(hash.prefix(6),radix:16) ?? 0
        let club=t.bpm>=118 && t.bpm<=148
        let palette=[0xff6331,0x59bbeb,0xffcb58,0xc594ff,0x61ddba,0xeb476e]
        return Self(scenes:[],colors:[0x121524,palette[seed%palette.count],0xf1eee7],
                    proof:0,rig:(seed/8)%6,air:club ? 8:4,seed:seed,hook:0)
    }
    func scene(_ group:SceneGroup,phrase:Int,move:Int?=nil,excluding previous:Int,ordinary:Int,landed:Bool=false)->Int {
        guard Self.supports(group) else{return ordinary}
        if let film {return film}
        if group == .musicVideo {
            if scenes.isEmpty {return 26} // Paint an abstract field in this slot.
            if landed {return scenes[hook]}
            if move != nil || scenes.count==1 {return scenes[0]}
            // Sixteen bars of the same location are allowed. Never substitute
            // unrelated geography only because the last camera was similar.
            return scenes[(max(0,phrase)/2)%scenes.count]
        }
        guard !scenes.isEmpty else{return ordinary}
        if landed {return scenes[hook]}
        if move==nil && ((group == .all && phrase%4 != 0) || (group == .film && phrase%3==2)) {
            return ordinary
        }
        return scenes.first(where:{$0 != previous}) ?? scenes[0]
    }
    var treatment:String {
        if let film, let cut=FilmLibrary.shared.scene(film) {
            return "\(Int((cut.coverage*100).rounded()))% matched   ·   \(cut.shots) shots"
        }
        if film == -7 {return "Balam Pichkari  •  4:49"}
        if film == -6 {return "Tunak Tunak Tun  •  5:03"}
        if film == -5 {return "DÁKITI  •  3:25"}
        if scenes.isEmpty {return proof==0 ? "Audio-reactive light":"Color and light only"}
        return scenes.map{WallScenes.names[$0]}.joined(separator:" → ")
    }

    // Without evidence for a setting, let the recording's palette, playback
    // position and spectrum shape the light. Never invent a location.
    func atmosphere(beat:Double,reduced:Bool)->StageFilm.Look {
        func linear(_ c:Int)->SIMD4<Float> {
            let v=SIMD4<Float>(Float((c>>16)&255),Float((c>>8)&255),Float(c&255),0)/255
            return v*v
        }
        let time=reduced ? 0:beat
        let family=[1,3,4,5,6,7][(seed/16)%6]
        let phase=Float(take)
        let speed:Float=(seed%2==0 ? 1 : -1)*(0.35+phase*0.57)
        let angle=(phase-0.5)*1.6+Float(sin(time*Double.pi/32))*0.14
        return StageFilm.Look(lens:SIMD4(angle,speed,0,0),
            key:linear(colors[1]),fill:linear(colors[2]),
            air:SIMD4(Float(family),phase,Float(3+time*0.39),1))
    }
    var take:Double {Double(seed)/16777216}
    func ride(_ scene:Int)->SIMD4<Float> {
        guard scene==42 else{return .zero}
        return SIMD4(Float(seed&255)/255,Float(take),Float((seed>>8)&255)/255-0.52,
                     [0.0,0.055,0.19,0.37][(seed>>16)%4])
    }
    func look(_ scene:Int,beat:Double,impact:Double,reduced:Bool)->StageFilm.Look {
        let shot=scenes.firstIndex(of:scene) ?? 0
        let phase=take*2*pi+Double(shot)*1.81
        let angle=reduced ? phase:phase+beat*pi/Double(8+(seed%3)*4)
        let c=cos(angle),s=sin(angle),d=sin(angle*0.5)
        let move:SIMD4<Double>
        switch rig {
        case 1:move=SIMD4(0.072*c,0.038*s,0.124*s,-0.125+0.07*d)
        case 2:move=SIMD4(0.17*s,0.014*c,0.015*d,-0.145)
        case 3:move=SIMD4(0.029*d,0.088*s,0.037*c,-0.10-0.09*s)
        case 4:move=SIMD4(0.037*c,0.018*s,0.023*d,-0.18+0.13*c)
        case 5:
            let edit=reduced ? 0:floor(beat/8)
            move=SIMD4(0.063*sin(phase+edit*1.8),0.024*d,0.034*s,-0.14+0.115*cos(edit*2.7+phase))
        default:move=SIMD4(0.04*c,0.018*d,0.015*s,-0.09+0.04*s)
        }
        func rgb(_ hex:Int,_ strength:Float)->SIMD4<Float> {
            SIMD4(Float((hex>>16)&255)/255,Float((hex>>8)&255)/255,Float(hex&255)/255,strength)
        }
        let key=rgb(colors[1],shot==0 ? 0.34:0.49)
        let fill=rgb(colors[2],0.22)
        return StageFilm.Look(lens:SIMD4<Float>(move),key:key,fill:fill,
                              air:SIMD4(Float(air),Float(take),reduced ? 0:Float(impact),Float(shot)))
    }
}

extension Stage {
    func videoCue(_ t:Track)->VideoCue {
        let version=FilmLibrary.shared.generation
        if version != filmVersion {videoCache.removeAll(keepingCapacity:true);filmVersion=version}
        let key=t.key
        let seconds=t.analysis?.seconds ?? booth?.decks.first(where:{$0.track?.key==key})?.duration
        if let old=videoCache[key],old.0==t.analysis?.stamp,old.1==seconds {return old.2}
        let cue=VideoCue.resolve(t,duration:seconds)
        videoCache[key]=(t.analysis?.stamp,seconds,cue)
        return cue
    }
}
extension Booth {
    func videoCoverage()->String {
        FilmLibrary.shared.refresh()
        let tracks=availableTracks.filter{$0.file != nil}
        let n=tracks.filter{FilmLibrary.shared.contains($0)}.count
        return "Song videos    ·    \(n) of \(tracks.count)"
    }
    func addVideoProgram(_ menu:NSMenu) {
        let scores=NSMenu()
        for (side,deck) in decks.enumerated() {
            guard let t=deck.track else{continue}
            let cue=VideoCue.resolve(t,duration:deck.duration)
            if side>0 { scores.addItem(.separator()) }
            let heading=(side==0 ? "A   ":"B   ")+String(t.title.prefix(44))
            scores.addItem(withTitle:heading,action:nil,keyEquivalent:"")
            scores.addItem(withTitle:(cue.film==nil ? "General visuals   ·   ":"")+cue.basis+"   ·   "+cue.treatment,action:nil,keyEquivalent:"")
        }
        scores.addItem(.separator())
        scores.addItem(withTitle:"Matched footage follows the decks. Other tracks use live visuals.",action:nil,keyEquivalent:"")
        let item=scores.addItem(withTitle:"Follow the songs",action:#selector(enableVideoGroup),keyEquivalent:"")
        item.target=self;item.state=stageScene==0 && stageGroup == .musicVideo ? .on:.off
        menu.addItem(withTitle:"Song visuals",action:nil,keyEquivalent:"").submenu=scores
    }
    @objc private func enableVideoGroup(){
        setProjectionMode(.directed);visuals()
    }
}
