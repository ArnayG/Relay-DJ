import Foundation

// A written arrangement is directional. Markers refer to a specific release
// in source seconds, then the file's measured bar phase and local pulses
// decide whether it can be played. None of the audio is distributed here.
struct PairRoutine {
    enum Pattern:Int {
        case rebuild=32,pickup,answer,breaks
    }
    let source:String,target:String,title:String,detail:String
    let pattern:Pattern
    // The voice, kit and chord turns are beat offsets from B's landing.
    // For a bounce the middle pair describes the phrase that returns to A.
    let voice,kit,music:Double
    let bounce:Double
    var style:Int {pattern.rawValue}
    var id:String {source+">"+target}
    private init(_ a:String,_ b:String,_ name:String,_ caption:String,_ action:Pattern,
                 _ lead:Double,_ drums:Double,_ chord:Double,_ reply:Double=0){
        source=a;target=b;title=name;detail=caption;pattern=action
        voice=lead;kit=drums;music=chord;bounce=reply
    }
    private struct Release {
        let code:String,artist:String,track:String
        let seconds,pivot:Double
        init(_ short:String,_ by:String,_ name:String,_ length:Double,_ downbeat:Double) {
            code=short;artist=SetPick.normalized(by);track=SetPick.normalized(name)
            seconds=length;pivot=downbeat
        }
        func recognizes(_ song:Track)->Bool {
            let title=SetPick.normalized(song.title)
            if PairRoutine.measuredReleases.contains(code) {
                return song.song.artist==artist && title==track
            }
            return song.song.artist.hasPrefix(artist) && title.hasPrefix(track)
        }
    }
    private static let records:[Release]=[
        .init("love","Rihanna","We Found Love",275,119.30),
        .init("child","Swedish House Mafia","Don't You Worry Child",335,96.06),
        .init("everything","Pitbull","Give Me Everything",266,44.95),
        .init("feeling","The Black Eyed Peas","I Gotta Feeling",291,90.70),
        .init("titanium","David Guetta","Titanium",217,78.93),
        .init("lucky","Daft Punk","Get Lucky",248,140.32),
        .init("pompeii","Bastille","Pompeii",233,64.50),
        .init("locked","Bruno Mars","Locked Out",234,58.48),
        .init("maybe","Carly Rae Jepsen","Call Me Maybe",199,28.32),
        .init("rather","Clean Bandit","Rather Be",268,105.56),
        .init("chick","David Guetta","Sexy Chick",211,10.92),
        .init("good","Flo Rida","Good Feeling",270,37.55),
        .init("wild","Flo Rida","Wild Ones",235,31.36),
        .init("floor","Jennifer Lopez","On The Floor",266,125.60),
        .init("firework","Katy Perry","Firework",233,77.29),
        .init("romance","Lady Gaga","Bad Romance",308,38.15),
        .init("dance","Lady Gaga","Just Dance",247,15.86),
        .init("poker","Lady Gaga","Poker Face",215,17.15),
        .init("party","LMFAO","Party Rock Anthem",375,221.62),
        .init("sexy","LMFAO","Sexy and I Know It",204,59.25),
        .init("stars","Nicki Minaj","Starships",261,109.58),
        .init("count","OneRepublic","Counting Stars",283,77.52),
        .init("psy","PSY","Gangnam Style",252,71.32),
        .init("only","Rihanna","Only Girl",251,16.38),
        .init("boom","The Black Eyed Peas","Boom Boom Pow",209,16.52),
        .init("bright","The Killers","Mr. Brightside",227,113.56),
        .init("wake","Avicii","Wake Me Up",250,85.17),

        // Local release durations and downbeats in seconds. Some of the
        // strongest changes are earlier than the largest detected drop.
        // Saturday uses the sung build, not the instrumental first break.
        .init("bolo","Daler Mehndi","Bolo Ta Ra Ra",313.03,43.55),
        .init("chaiyya","Sukhwinder Singh","Chaiyya Chaiyya",414.43,94.41),
        .init("tunak","Daler Mehndi","Tunak Tunak Tun",303.13,36.30),
        .init("chammak","Akon","Chammak Challo",229.09,38.01),
        .init("gali","Lehmber Hussainpuri","Sadi Gali",274.52,50.54),
        .init("mundian","Panjabi MC","Mundian To Bach Ke",247.89,36.97),
        .init("badta","Benny Dayal","Badtameez Dil",252.77,45.87),
        .init("chudiyan","Amit Kumar","Bole Chudiyan",408.13,96.54),
        .init("balam","Vishal Dadlani","Balam Pichkari",288.90,77.28),
        .init("disco","Vasundhara Das","It's the Time to Disco",333.09,104.28),
        .init("dhoom","Sunidhi Chauhan","Dhoom Machale",374.72,72.00),
        .init("dus","K.K.","Dus Bahane",206.95,55.12),
        .init("desi","Shankar Mahadevan","Desi Girl",306.99,19.29),
        .init("goat","Diljit Dosanjh","G.O.A.T.",223.64,21.82),
        .init("insane","AP Dhillon","Insane",206.06,48.50),
        .init("lover","Diljit Dosanjh","Lover",190.00,48.04),
        .init("players","Badshah","Players",171.27,69.82),
        .init("cheques","Shubh","Cheques",183.76,21.37),
        .init("softly","Karan Aujla","Softly",155.16,26.14),
        .init("jhumka","Arijit Singh","What Jhumka",213.61,84.74),
        .init("withyou","AP Dhillon","With You",154.55,18.77),
        .init("raat","Madhubanti Bagchi","Aaj Ki Raat",228.62,95.21),
        .init("millionaire","Yo Yo Honey Singh","Millionaire",199.11,20.00),
        .init("tauba","Karan Aujla","Tauba Tauba",207.16,10.16),
        .init("boyfriend","Karan Aujla","Boyfriend",160.80,30.86),
        .init("reason","Karan Aujla","For A Reason",180.00,38.67),
        .init("ashke","Karan Aujla","Ashke",217.63,63.61),
        .init("tumhi","Neeraj Shridhar","Tumhi Ho Bandhu",282.10,65.03),
        .init("saturday","Indeep Bakshi","Saturday Saturday",210.80,59.08),
        .init("gallan","Yashita Sharma","Gallan Goodiyaan",296.50,16.50),
        .init("aankh","Neha Kakkar","Aankh Marey",212.75,65.08),
        .init("bang","Benny Dayal","Bang Bang",320.01,16.05),
        .init("three60","Charli xcx","360",133.81,8.22),
        .init("three65","Charli xcx","365",203.62,79.49),
        .init("vondutch","Charli xcx","Von dutch",164.29,30.70),
        .init("levitating","Dua Lipa","Levitating",203.81,9.59),
        .init("houdini","Dua Lipa","Houdini",185.92,51.42),
        .init("training","Dua Lipa","Training Season",209.49,47.36),
        .init("lovemenot","Ravyn Lenae","Love Me Not",213.47,17.20),
        .init("kiss","Calvin Harris","One Kiss",213.45,7.99),
        .init("camefor","Calvin Harris","This Is What You Came For",223.37,47.46),
        .init("babyboy","Beyoncé","Baby Boy",244.83,82.08),
        .init("shake","MOLIY","Shake It To The Max (FLY) (Remix)",178.82,105.34),
        .init("squabble","Kendrick Lamar","squabble up",157.99,9.44),
        .init("pepas","Farruko","Pepas",287.12,60.10),
        .init("migente","J Balvin","Mi Gente",185.72,37.05),
        .init("usa","Miley Cyrus","Party In The U.S.A.",202.07,45.21),
        .init("yeah","USHER","Yeah!",250.37,83.78),
        .init("kuduro","Don Omar","Danza Kuduro",199.21,44.72),
        .init("onedance","Drake","One Dance",173.98,53.10),
        .init("taki","DJ Snake","Taki Taki",212.50,50.01),
        .init("work","Rihanna","Work",219.34,10.74)
    ]
    private static let releases=Dictionary(uniqueKeysWithValues:records.map{($0.code,$0)})
    private static let byArtist=Dictionary(grouping:records){$0.artist}
    static func lookup(_ track:Track)->String? {
        // Avoid doing regular-expression work for each song pair.
        let name=track.song.artist
        if let list=byArtist[name] {return list.first{$0.recognizes(track)}?.code}
        guard let key=byArtist.keys.first(where:{name.hasPrefix($0)}) else{return nil}
        return byArtist[key]?.first{$0.recognizes(track)}?.code
    }
    // Fractional turns follow gaps in the isolated vocal. For an answer
    // the second and third switches use the same offset, one reply apart.
    private static let arrangements:[Self]=[
        .init("chaiyya","reason","Train reply","Karan for a bar, Chaiyya for a bar, then back to Karan",.answer,-12,1,-2,4),
        .init("reason","chaiyya","Chaiyya break","Carry Karan through the vocal gap, then open the Chaiyya drums",.breaks,-1,0,-2,4),
        .init("chaiyya","cheques","Cheques drop","Keep Chaiyya singing until Shubh’s first full kick",.rebuild,-0.5,-2,-2),
        .init("goat","softly","Softly first","Let Karan ride Diljit’s kit before the Softly bass lands",.pickup,-14,0,1),
        .init("chudiyan","tauba","Tauba cue","Catch Karan’s short pickup over the Bole Chudiyan groove",.pickup,-5.5,0,1),
        .init("tauba","chudiyan","Wedding reply","Two beats of Bole Chudiyan, two back to Tauba, then the chorus",.answer,-10.75,-2,-4,2),
        .init("boyfriend","millionaire","Millionaire intro","Bring Honey Singh in early, hold Boyfriend’s drums to the drop",.pickup,-11,0.5,-1.5),
        .init("millionaire","boyfriend","Karan’s reply","Karan takes a bar, Honey Singh answers, then Boyfriend’s bass",.answer,-12.5,-1,2,4),
        .init("insane","mundian","Mundian break","Cut Panjabi MC’s drums into Insane, leave a beat for the bass",.breaks,-12,0,-1,2),
        .init("mundian","insane","AP over MC","Mundian’s drums stay under AP’s long vocal pickup",.pickup,-15,0,1.5),
        .init("mundian","usa","Miley over MC","Miley takes the pickup, Mundian’s kit stays one bar late",.pickup,-8.75,4,0),
        .init("badta","jhumka","Jhumka reply","Give Jhumka one bar, answer with Benny, bring back the new lead",.answer,-12,0,-2,4),
        .init("jhumka","badta","Benny’s break","Chase the Badtameez drums under Jhumka before the last bar",.breaks,-4,0,0,2),
        .init("dhoom","levitating","Dua over Dhoom","Dua opens over Sunidhi’s beat, the kit waits for the bass",.pickup,-15,1,0.5),
        .init("levitating","dhoom","Dhoom drive","Bring the Dhoom kit under Dua, then trade voices in the last bar",.rebuild,-4,-10,-5),
        .init("dus","players","Players’ entrance","Lay Players over the Dus Bahane rhythm before its kick returns",.pickup,-12,1,-2),
        .init("players","dus","K.K. answers","Give K.K. a bar, return to Players, then drop Dus Bahane",.answer,-12.75,-1,1,4),
        .init("balam","lover","Diljit at Holi","Diljit over Balam Pichkari, hold back the new chords",.pickup,-12.5,0,2),
        .init("lover","balam","Holi drum fill","Alternate the two kits, clear one beat for Balam Pichkari",.breaks,-6,0,-1,4),
        .init("lover","bang","Diljit encore","Keep Diljit over the first six beats of Bang Bang’s instrumental",.rebuild,6,-2.5,-1),
        .init("lover","kiss","One Kiss intro","Dua’s opening phrase over Lover, then Calvin’s bass on the one",.pickup,-15,0,1),
        .init("lovemenot","raat","Ravyn at night","Ravyn stays over the instrumental turn in Aaj Ki Raat",.rebuild,6,-8,-2),
        .init("withyou","gallan","Gallan chorus","Move from AP to Gallan’s vocal build before the first full beat",.pickup,-13,0,0),
        .init("chammak","ashke","Akon to Aujla","Bring Karan in three bars before the Ashke low end arrives",.pickup,-12,0,-1),
        .init("ashke","chammak","Akon answers","Akon takes two beats, Karan answers two, then Chammak’s kit",.answer,-8,-2,1,2),
        .init("chammak","desi","Desi Girl cue","Hold Akon through the thin intro, reveal Desi Girl on the pickup",.rebuild,-3,-1,1),
        .init("gali","saturday","Saturday kickoff","Cut Saturday’s drums into Sadi Gali, then pull the kick",.breaks,-6,0,-1,2),
        .init("gali","vondutch","Von dutch pickup","Charli rides Sadi Gali for three bars before the Von dutch drop",.pickup,-12,1,-1),
        .init("vondutch","gali","Sadi drum chase","Bring Sadi Gali’s drums under Charli, then double the cuts",.breaks,-5,0,0,4),
        .init("aankh","kuduro","Kuduro reply","Kuduro calls for a bar, Aankh Marey answers before the bass",.answer,-11.25,1,-2,4),
        .init("kuduro","pepas","Don Omar encore","Hold Don Omar over the first two bars of Pepas’ instrumental",.rebuild,8,-1.5,-0.5),
        .init("tunak","bolo","Daler’s double","Bring Bolo’s drums under Tunak, keep the singer to the pickup",.rebuild,-1,-10,-3),
        .init("bolo","tunak","Tunak pickup","Trade Daler’s vocals first, let the Tunak bass land last",.pickup,-11,-3,-2),
        .init("disco","tumhi","After the disco","Bring Tumhi Ho drums over the disco beat, pull the kick",.breaks,-4,0,-0.5,2),
        // Hip-hop, dancehall and pop pairs.
        .init("squabble","onedance","Drake on the reply","Drake opens, Kendrick takes one more bar, One Dance lands",.answer,-10.75,0,1,4),
        .init("onedance","squabble","Kendrick upfront","Open Kendrick over One Dance, turn the drums after the vocal",.pickup,-14,-1,-3),
        .init("migente","yeah","Usher’s answer","Tease Usher, leave J Balvin one bar, bring in the Yeah! kit",.answer,-13,2,-2,4),
        .init("yeah","migente","Mi Gente break","Trade drums under Usher, leave the final beat for Mi Gente",.breaks,-4,0,-0.5,2),
        .init("three60","three65","Five days later","Lay 365 over 360’s beat, save the new drums for the turn",.pickup,-14,0,-2),
        .init("three65","three60","360 reset","Keep 365’s vocal through the sparse intro, reset on 360’s kick",.rebuild,-1,0,-1),
        .init("houdini","training","Dua versus Dua","A bar of Training Season for one more bar of Houdini",.answer,-12.5,1,-2,4),
        .init("kiss","camefor","Rihanna pickup","Rihanna on the One Kiss rhythm before the new bass",.pickup,-13,1,-3),
        .init("shake","taki","Taki answer","Trade two-beat vocal replies, then switch to DJ Snake’s kit",.answer,-8,-1,0.5,2),
        .init("work","babyboy","Beyoncé on Work","Carry Rihanna’s drums under Beyoncé’s two-bar pickup",.pickup,-9.75,-1,-3)
    ]
    private static let measuredIDs=Set(arrangements.map(\.id))
    private static let measuredReleases=Set(arrangements.flatMap{[$0.source,$0.target]})
    static let book:[Self]=[
        .init("love","child","John Martin","John Martin over Rihanna’s drums, then the synth drop",.pickup,-12,0,-2),
        .init("child","love","Rihanna return","Bring in Rihanna, pull out the kick, land the synth",.breaks,-12,0,-0.5,4),
        .init("love","titanium","Sia pickup","Slip Sia over Rihanna’s beat, swap drums at the drop",.pickup,-15,-1,1),
        .init("titanium","love","Calvin drop","Keep Sia, switch the snare roll, drop the lead",.rebuild,-4,-9,0),
        .init("love","feeling","Tonight","Pass the chant back and forth over Rihanna’s beat",.answer,-12,-1,3,4),
        .init("feeling","love","Neon break","Peas over a rising snare, one beat of air, synth",.breaks,-6,0,0,2),
        .init("love","only","Rihanna flip","Keep Rihanna up while the next backing takes over",.rebuild,0,-9,-3),
        .init("only","love","Two Rihannas","Cross the two hooks on the last four beats",.pickup,-4,0,0.5),
        .init("child","everything","Miami chorus","Let Ne-Yo lead over the piano before the full beat",.pickup,-8,-0.5,1.5),
        .init("everything","child","Piano lift","Bring the piano first, then John Martin and the drop",.rebuild,-9,-3,-12),
        .init("child","titanium","Piano to Sia","Leave the piano under Sia, open the next kit in stages",.pickup,-14,-6,1),
        .init("titanium","child","Vocal handoff","Sia hands two bars to John Martin before the drop",.pickup,-8,-0.5,-2),
        .init("feeling","everything","Two tonights","Trade the two chants, then hand the low end to Pitbull",.answer,-12,-2,0,4),
        .init("everything","feeling","Peas reply","Chant, four beats back to Pitbull, then the Peas",.answer,-14,-1,2,4),
        .init("everything","party","Shuffle call","Leave room for LMFAO’s one-bar cue, drop into shuffle",.breaks,-4,0,-1,2),
        .init("party","everything","Miami bounce","Keep the shuffle drums through the Ne-Yo pickup",.pickup,-8,4,0),
        .init("party","psy","Dance battle","LMFAO and PSY trade drums, then a one-beat break",.breaks,-5,0,0,4),
        .init("psy","party","Shuffle reply","Tease the shuffle kit twice under PSY’s last bar",.breaks,-4,0,-1.5,2),
        .init("party","sexy","LMFAO cut","Interrupt the shuffle with two short vocal answers",.answer,-12,1,2,2),
        .init("sexy","party","Shuffle reset","Pull the kit away for the final LMFAO cue",.breaks,-4,0,0,2),
        .init("child","party","Shuffle break","Swedish House melody under LMFAO’s isolated cue",.breaks,-4,0,1,1),
        .init("party","child","Piano break","Slip the piano under the shuffle and clear the last line",.rebuild,-8,-2,-12),
        .init("stars","party","Launch pad","Trade the drum fill before the shuffle lands",.breaks,-4,0,0,4),
        .init("party","stars","Nicki lift","Nicki’s pickup rides the shuffle before the synth drop",.pickup,-12,0,-1),
        .init("everything","stars","Starships","Tease Nicki, back to Pitbull, then the Starships drop",.answer,-12,-2,0,4),
        .init("stars","everything","Ne-Yo reply","Put Ne-Yo over the synth and hold back the new chords",.pickup,-8,-2,4),
        .init("poker","dance","Gaga exchange","Keep the Poker Face pulse through the Just Dance entry",.pickup,-4,4,-1),
        .init("dance","poker","Poker cut","Slide the Poker Face synth under a held Gaga lead",.rebuild,3,-8,-3),
        .init("romance","poker","Gaga bass","Trade the bass pattern under the Bad Romance vocal",.answer,0,-8,0,2),
        .init("poker","romance","Gaga chant","Tease the chant over Poker Face, answer, then release",.answer,-12,2,1,4),
        .init("dance","romance","Gaga switch","Open the chant over Just Dance and swap drums late",.pickup,-8,3,-1),
        .init("maybe","dance","Phone to club","Keep Carly on top of the incoming Gaga groove",.rebuild,1,-7,-3),
        .init("romance","maybe","Call back","Carly answers Gaga, then the string riff takes over",.answer,-12,0,-2,4),
        .init("maybe","rather","String relay","Pass the string part to Clean Bandit ahead of the kit",.rebuild,-4,1,-8),
        .init("rather","maybe","Carly pickup","Bring the vocal in over Clean Bandit’s string groove",.pickup,-12,3,0),
        .init("titanium","wild","Sia duet","Answer Sia with her second hook over the first backing",.answer,-12,-2,0,4),
        .init("wild","titanium","Sia return","Tease Titanium, hold Flo Rida’s beat under Sia",.pickup,-15,1,0),
        .init("feeling","good","Two feelings","Swap the chants before Flo Rida takes the downbeat",.answer,-12,-1,2,4),
        .init("good","feeling","Feeling reply","Let the Peas answer Flo Rida in four-beat phrases",.answer,-12,0,2,4),
        .init("feeling","boom","Boom reply","Keep the Peas on both sides, trade one bar at a time",.answer,-12,-2,1,4),
        .init("boom","feeling","Tonight reprise","Strip Boom Boom Pow to drums beneath the new chant",.pickup,-12,2,-5),
        .init("chick","floor","Club strings","Let the string riff in under the Guetta groove",.rebuild,0,2,-7),
        .init("floor","chick","Guetta drop","Bring the drum fill across the Latin backing",.breaks,-8,0,1,2),
        .init("love","firework","Katy pickup","Sing over the Calvin groove, open the new backing late",.pickup,-12,1,2),
        .init("firework","love","Firework break","Keep Katy above the snare build, lose the kick for a beat",.breaks,-4,0,0,2),
        .init("pompeii","child","Choir to piano","Piano answers the Pompeii chant before the synth drop",.rebuild,-8,-1,-12),
        .init("child","pompeii","Bastille choir","Pass the chant from John Martin to Bastille",.answer,-12,2,-1,4),
        .init("lucky","count","Guitar relay","The new guitar takes over under the Daft Punk groove",.rebuild,-4,1,-10),
        .init("count","lucky","Disco guitar","Let the funk guitar lead before trading the bassline",.pickup,-12,2,-6),
        .init("locked","bright","Guitar rush","Hand the groove to the Killers a bar before the vocal",.rebuild,0,-4,-7),
        .init("bright","locked","Mars reply","Bruno Mars answers the Killers in two two-bar phrases",.answer,-12,1,0,4),
        .init("wake","child","Acoustic lift","Swedish House piano over Avicii’s acoustic rhythm",.rebuild,-8,0,-12),
        .init("child","wake","Avicii return","Swap piano for guitar and let Avicii’s kick take it home",.pickup,-12,0,-4)
    ]+arrangements
    static let catalog=Dictionary(uniqueKeysWithValues:book.map{($0.id,$0)})
    static func find(_ from:Track,_ to:Track)->Self? {
        guard let a=lookup(from),let b=lookup(to) else{return nil}
        return catalog[a+">"+b]
    }
}


extension PairRoutine {
    // The arrival is the musical downbeat halfway through eight bars.
    // Preserve the target arrangement. Re-evaluate A every time the DJ asks
    // for it, so a late click doesn't launch an expired source position.
    func plan(_ a:ScoredSide,_ b:ScoredSide,near:Double?=nil,limit:Double)->PairPlan? {
        let measured=Self.measuredIDs.contains(id),tolerance=measured ? 0.45:1.75
        guard let record=Self.releases[target],let original=Self.releases[source],
              a.known,b.known,abs(a.beat/a.speed-b.beat/b.speed)<0.001,
              abs(b.length-record.seconds)<tolerance,abs(a.length-original.seconds)<tolerance,
              let x=a.map,let y=b.map,let singer=a.stem,let next=b.stem,
              singer.frames==a.frames,next.frames==b.frames,
              let first=a.bassMap,let other=b.bassMap,first.stereoReady,other.stereoReady,
              first.frames==a.frames,other.frames==b.frames else{return nil}
        let half=16,span=Double(half)*a.beat,post=Double(half)*b.beat
        let at=b.grid+((record.pivot-b.grid)/(4*b.beat)).rounded()*4*b.beat
        guard abs(at-record.pivot)<0.15,at>=post,at+post<=min(limit,b.length-4*b.beat-0.21),
              y.density(at:at,beats:8)>=0.36,y.bass(at:at,beats:8)>0.21 else{return nil}
        let trust=y.timingTrust(at:at,half:half)
        guard trust>0.59 else{return nil}
        let line=next.voiced(at+voice*b.beat,at+(voice+6)*b.beat)
        if (pattern == .pickup && voice < -3 || pattern == .answer && voice < -2) && line<0.17 {return nil}
        if measured {
            guard trust>0.72,y.density(at:at,beats:8)>0.53,y.bass(at:at,beats:8)>0.32 else{return nil}
            // Test the actual audible stems, including the return after a
            // reply. A loud chorus after a silent pickup isn't a pickup.
            func lead(_ start:Double,_ beats:Double)->Double {
                next.voiced(at+start*b.beat,at+(start+beats)*b.beat)
            }
            switch pattern {
            case .pickup:
                guard lead(voice,min(-voice,4))>=0.35 else{return nil}
            case .answer:
                guard lead(voice,bounce)>=0.35,lead(voice+2*bounce,4)>=0.32 else{return nil}
            case .breaks:
                // These cuts open B's kit on the offbeat. Reject a break
                // if the separated drums are silent until the landing.
                var hits=0
                for i in -8 ... -2 {
                    let beat=at+Double(i)*b.beat
                    if (3...7).contains(where:{ j in
                        let sample=other.sample(beat+Double(j)*b.beat/8)
                        return max(sample.kick,sample.hats)>0.25
                    }){hits+=1}
                }
                guard hits>=2 else{return nil}
            case .rebuild:break
            }
        }
        let firstCue=a.position+(near==nil ? 0.84:3.0)*a.speed+span
        let preferred=near.map{$0-span} ?? (firstCue+4*a.beat)
        let left=max(firstCue,preferred-(near==nil ? 4*a.beat:9))
        let right=min(a.length-span-0.15,preferred+(near==nil ? 16*a.beat:9))
        guard left<=right else{return nil}
        let bar=4*a.beat
        let start=a.grid+ceil((left-a.grid)/bar)*bar
        var winner:PairPlan?
        for out in stride(from:start,through:right,by:bar){
            let early=x.density(at:out-span,beats:8)
            let body=x.density(at:out-8*a.beat,beats:8)
            let kick=x.bass(at:out-8*a.beat,beats:8)
            let confidence=min(trust,x.timingTrust(at:out,half:half))
            guard confidence>0.60,min(body,early)>0.37,kick>0.28 else{continue}
            let turn=out+voice*a.beat
            let cut=singer.voiced(turn-0.11,turn+0.11)
            let phrase=singer.voiced(out-span,turn)
            let answerA=singer.voiced(turn+bounce*a.beat,turn+2*bounce*a.beat)
            if pattern == .answer && voice<0 && answerA<(measured ? 0.32:0.14) {continue}
            // Instrumental drops written for an outgoing singer require
            // that singer to still be present over the new backing.
            if measured && voice>0 && singer.voiced(out,turn)<0.35 {continue}
            let lead=pattern == .answer ? answerA:phrase
            let release=x.density(at:out+4*a.beat,beats:4)-body
            let pulse=0.82*min(kick,y.bass(at:at))+0.58*body+0.48*lead
            let cost=abs(out-preferred)*(near==nil ? 0.12:0.062)+cut*0.45+0.24*abs(release)
            var score=pulse+confidence+0.26*line-cost
            if measured {
                // Prefer the end of a four- or eight-bar group counted
                // from A's own measured hook. Never wait past this window.
                let distance=(out-original.pivot)/bar
                let group=Int(distance.rounded())
                if abs(distance-Double(group))<0.08 {
                    if group.isMultiple(of:8){score+=0.30}
                    else if group.isMultiple(of:4){score+=0.15}
                }
                if pattern == .answer {
                    let reply=turn+bounce*a.beat,finish=reply+bounce*a.beat
                    let startCut=singer.voiced(reply-0.11,reply+0.11)
                    let endCut=singer.voiced(finish-0.11,finish+0.11)
                    score+=0.24*cut-0.12*(startCut+endCut)
                }
            }
            if score>(winner?.score ?? 0.42) {
                winner=PairPlan(exit:out+span,hit:at+post,bars:8,score:score,clash:0,
                                outgoingSwitch:out,incomingSwitch:at)
            }
        }
        return winner
    }

    func make(_ a:SongSide,_ b:SongSide,near:Double?=nil,limit:Double)->Edit? {
        guard let p=plan(a,b,near:near,limit:limit),
              var edit=Edit(prepared:a,next:b,style:style,exit:p.exit,hit:p.hit,bars:p.bars) else{return nil}
        edit.routine=self
        return edit
    }

    func step(_ z:Double)->String {
        let t=z-16
        if t<voice {return music<voice && t>=music ? "Trade the chords":"Hold the groove"}
        switch pattern {
        case .pickup:return t<0 ? "Lift the vocal":"Reveal the full band"
        case .breaks:return t < -1 ? "Chase the drums":t<0 ? "Pull the kick":"Drop"
        case .answer:
            if t<voice+bounce {return "Call"}
            if t<voice+2*bounce {return "Answer"}
            return t<0 ? "Return to the new hook":"Trade the basslines"
        case .rebuild:return t<kit ? "Bring in the hook":t<0 ? "Split the bands":"Release the backing"
        }
    }
}

// --check --routines uses the same loaded metadata and planner as the
// suggestion panel. It needs no audio buffers, engines or lyric text.
private struct RoutineSide:ScoredSide {
    let track:Track,analysis:TrackAnalysis
    var position:Double,speed=1.0
    var known:Bool {track.bpm>0}
    var beat:Double {known ? 60/track.bpm:0.5}
    var grid:Double {analysis.grid}
    var frames:Int {analysis.frames}
    var length:Double {analysis.seconds}
    var map:PhraseMap? {analysis.phrases}
    var stem:VocalStem? {track.stem}
    var bassMap:BassMap? {track.bassMap}
}

extension PairRoutine {
    fileprivate static func audit(_ tracks:[Track])throws {
        var available=[String:RoutineSide]()
        for track in tracks {
            guard let code=lookup(track),let spec=releases[code],let cache=track.analysis,
                  cache.frames==track.stem?.frames,cache.frames==track.bassMap?.frames,
                  track.bassMap?.stereoReady==true,abs(cache.seconds-spec.seconds)<1.75 else{continue}
            if let old=available[code],abs(old.length-spec.seconds)<=abs(cache.seconds-spec.seconds){continue}
            available[code]=RoutineSide(track:track,analysis:cache,position:cache.opening)
        }
        var live=0,prepared=0,newLive=0,newReady=0,newPrepared=0
        var tested=0,passed=0,shifted=0,minimumTrust=1.0
        for move in book {
            guard let spec=releases[move.target],releases[move.source] != nil,
                  (-15...10).contains(move.voice),move.pattern != .answer || move.bounce>0 else{
                throw BuildFailure("Invalid authored move "+move.id)
            }
            guard var a=available[move.source],var b=available[move.target] else{continue}
            let recent=measuredIDs.contains(move.id)
            if recent {newReady+=1}
            guard find(a.track,b.track)?.id==move.id else{throw BuildFailure("Pair lookup changed • "+move.id)}
            let match=DeckMatch(a.track,speed:1,shift:0,locked:false,to:b.track)
            guard match.synced,match.compatible else{
                if recent {print("Routine withheld",move.id,"tempo or key")}
                continue
            }
            b.speed=match.rate
            func valid(_ plan:PairPlan,_ limit:Double)->Bool {
                plan.bars==8 && plan.score.isFinite && plan.exit<a.length && plan.hit<=limit &&
                plan.outgoingSwitch-16*a.beat>a.position && abs(plan.incomingSwitch-spec.pivot)<0.15 &&
                abs(plan.exit-plan.outgoingSwitch-16*a.beat)<0.0001 &&
                abs(plan.hit-plan.incomingSwitch-16*b.beat)<0.0001 && abs(match.shift)<=1
            }
            var windows=0,first:PairPlan?
            let opening=a.position
            for position in [opening]+[0.12,0.20,0.30,0.42,0.50,0.62,0.72,0.80].map({a.length*$0}) {
                a.position=position
                if recent {tested+=1}
                guard let result=move.plan(a,b,limit:b.length) else{continue}
                guard valid(result,b.length) else{throw BuildFailure("Unsafe live routine "+move.id)}
                if first==nil {
                    var offTempo=b
                    offTempo.speed*=1.03
                    guard move.plan(a,offTempo,limit:b.length)==nil,move.plan(a,b,limit:result.hit-0.02)==nil
                    else{throw BuildFailure("Missed tempo or cue gate "+move.id)}
                    first=result
                    if recent {
                        if match.shift != 0 {shifted+=1}
                        minimumTrust=min(minimumTrust,b.analysis.phrases.timingTrust(at:result.incomingSwitch,half:16))
                    }
                }
                windows+=1
            }
            if recent {passed+=windows}
            if windows>0 {live+=1;if recent {newLive+=1}}
            a.position=opening
            let limit=min(b.length*0.68,b.length-2.1-77.4*b.speed)
            var possible=false
            for seconds in [60.0,90,120] {
                guard let result=move.plan(a,b,near:opening+seconds,limit:limit) else{continue}
                guard valid(result,limit) else{throw BuildFailure("Unsafe prepared routine "+move.id)}
                possible=true
            }
            if possible {prepared+=1;if recent {newPrepared+=1}}
            if recent {
                let entry=first.map{String(format:"%.2f s", $0.incomingSwitch)} ?? "withheld"
                print("Routine",move.id,entry,"windows",windows,"prepared",possible,
                      "BPM",String(format:"%.2f → %.2f",b.track.bpm,a.track.bpm),"shift",match.shift)
            }
        }
        print("Named routines",book.count,"live",live,"prepared",prepared,"added",arrangements.count,
              "added with both releases",newReady,"added live",newLive,"added prepared",newPrepared)
        if passed>0 {
            print("Added routine windows",passed,"of",tested,"key shifts",shifted,
                  "minimum landing pulse confidence",String(format:"%.3f",minimumTrust))
        }
        guard live>0 else{throw BuildFailure("No matching pair of analyzed releases with all four stems")}
    }
}

extension Booth {
    func auditRoutines()throws {
        guard CommandLine.arguments.contains("--check"),CommandLine.arguments.contains("--routines") else{return}
        try PairRoutine.audit(availableTracks)
    }
}
