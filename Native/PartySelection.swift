import Foundation

/// Party spans several genres. Keep the original classifications intact so
/// a recording can be found in both Party and its own crate.
final class PartySelection {
    private var revision:Int?
    private var dancing=[Track]()
    private var omitted=Set<Int>()

    // Existing singalongs can work even when the analyzer hears the pulse
    // at half speed. Use the complete normalized title for these exceptions.
    private static let singalongs=Set([
        "Mr. Brightside","Sex on Fire","Locked Out Of Heaven","Thrift Shop","Troublemaker",
        "What Makes You Beautiful","California Gurls","goosebumps","Counting Stars","Blurred Lines",
        "Pompeii","Forget You","Fight For This Love","Viva La Vida","Don't Stop Believin",
        "Price Tag","Payphone","Roar","I Knew You Were Trouble","What's My Name",
        "Meet Me Halfway","Rolling in the Deep"
    ].map(SetPick.titleKey))
    private static let sets:Set<String>=["Calvin","Pangbourne","kendollaz","reggaeton","Party",
        "Rap","Latin","World","BadBunny","International"]
    private static let rhythm:Set<String>=["Dance","House","Dancehall","Reggaeton","Afrobeats",
        "Drum & Bass","UK Garage","Funk"]

    static func fits(_ t:Track,source:String?)->Bool {
        let tags=t.crates,energy=t.analysis?.energy
        if let source,sets.contains(source) {return (energy ?? 1)>=0.70}
        if tags.contains(where:rhythm.contains) {return (energy ?? 1)>=0.70}
        if let separator=t.song.record.firstIndex(of:"|"),
           singalongs.contains(String(t.song.record[t.song.record.index(after:separator)...])) {return true}
        // On local imports, a fast reported tempo alone is weak evidence.
        // Half-time rap and bass records can have a strong double-time feel.
        guard let energy,t.bpm>0 else{return false}
        if tags.contains("Hip-Hop") || tags.contains("Bass") {
            let pulse=t.bpm<80 ? 2*t.bpm:t.bpm
            return energy>=0.80 && (88...180).contains(pulse)
        }
        return energy>=0.81 && (96...168).contains(t.bpm) &&
            tags.contains(where:{["Pop","Rock","R&B"].contains($0)})
    }

    private func update(_ booth:Booth) {
        guard revision != booth.records.filterRevision else{return}
        revision=booth.records.filterRevision
        let hidden=booth.library.filter{booth.hiddenTracks.contains($0.key)}
        let records=Set(hidden.map{$0.song.record})
        // Only infer an artist preference from multiple different electronic
        // tracks the DJ hid. One rejected remix should not blacklist an artist.
        var disliked=[String:Set<String>]()
        for t in hidden where !t.song.artist.isEmpty && t.crates.contains("Electronic") {
            disliked[t.song.artist,default:[]].insert(t.song.record)
        }
        dancing.removeAll(keepingCapacity:true);omitted.removeAll(keepingCapacity:true)
        for t in booth.library {
            if booth.hiddenTracks.contains(t.key) || records.contains(t.song.record) {
                omitted.insert(t.index);continue
            }
            let similar=(disliked[t.song.artist]?.count ?? 0)>=2 && t.crates.contains("Electronic")
            let label=t.file?.lastPathComponent.localizedCaseInsensitiveContains("NCS Release")==true
            if (similar || label) && !booth.starred.contains(t.key) {
                omitted.insert(t.index);continue
            }
            if Self.fits(t,source:booth.records.releases[t.index]?.source) {dancing.append(t)}
        }
    }
    func party(_ booth:Booth)->[Track] {update(booth);return dancing}
    func allowed(_ tracks:[Track],_ booth:Booth)->[Track] {
        update(booth)
        return omitted.isEmpty ? tracks:tracks.filter{!omitted.contains($0.index)}
    }
}

extension Booth {
    func checkPartySelection()throws {
        let hidden=Set(library.lazy.filter{self.hiddenTracks.contains($0.key)}.map{$0.song.record})
        let pool=partyTracks
        let ids=Set(pool.map(\.index))
        guard ids.count==pool.count,!pool.contains(where:{hidden.contains($0.song.record)}) else{
            throw BuildFailure("A hidden recording or duplicate file reappeared in Party")
        }
        let rap=availableTracks.filter{records.releases[$0.index]?.source=="Rap" && !hidden.contains($0.song.record)}
        let crossovers=pool.filter{!$0.crates.contains("Dance") && records.releases[$0.index] != nil}
        guard rap.filter({($0.analysis?.energy ?? 1)>=0.70}).allSatisfy({ids.contains($0.index)}) else{
            throw BuildFailure("Party missed a curated rap recording")
        }
        var example=Track(title:"Untitled",genre:"Local file",bpm:65,file:nil,index:-1)
        example.classifications=["Hip-Hop"]
        guard PartySelection.fits(example,source:"Rap") else{throw BuildFailure("Half-time rap was lost")}
        example.classifications=[RecordFilter.hindi]
        guard !PartySelection.fits(example,source:"Dhurandhar") else{throw BuildFailure("Admitted an entire soundtrack")}
        print("Party",pool.count,"curated crossovers",crossovers.count,"rap",rap.count,
              "Hindi + Punjabi",pool.filter{$0.crates.contains(RecordFilter.hindi)}.count)
    }
}
