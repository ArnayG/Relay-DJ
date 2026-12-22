import AppKit
import AVFoundation

// References can be searched or opened in Music. They are never fake Tracks:
// no deck index, no audio buffers, and no way to include one in a show.
struct SetPick:Codable,Hashable {
    let id,title,artist,source,url:String
    let year:Int,genres:[String]
    var appleURL:URL? {
        guard let u=URL(string:url),u.scheme=="https",u.host=="music.apple.com" else{return nil}
        return u
    }
    static let releases:[SetPick]=["SetPicks.json","International.json"].flatMap {
        decodeLocal([SetPick].self,at:partyRoot.appendingPathComponent($0)) ?? []
    }.filter{
        !$0.title.isEmpty && !$0.artist.isEmpty && $0.appleURL != nil
    }
    static let showcases=[
        ("Calvin","Calvin Harris · Coachella ’23"),
        ("Pangbourne","Skrillex / Fred again.. / Four Tet"),
        ("kendollaz","Kendollaz · Rap & R&B"),
        ("reggaeton","Reggaetón · Old + New"),
        ("zee","Zee Music · House Party"),
        ("BadBunny","Bad Bunny · Party picks"),
        ("Dhurandhar","Dhurandhar · Both films")
    ]
    var reference:String {
        if source=="International" {return RecordFilter.iconic}
        if let set=Self.showcases.first(where:{$0.0==source}) {return set.1}
        if genres.contains("Hindi + Punjabi") {return year<2010 ? "Desi classics":year<2020 ? "2010s desi party":"Newer desi hits"}
        return "Party favorites"
    }
    static func normalized(_ text:String)->String {
        text.folding(options:[.diacriticInsensitive,.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .unicodeScalars.filter{CharacterSet.alphanumerics.contains($0) || CharacterSet.nonBaseCharacters.contains($0)}
            .map(String.init).joined()
    }
    static func titleKey(_ text:String)->String {
        let trimmed=text.replacingOccurrences(of:#"^\s*\d{1,3}[\s.\-]+"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#"(?i)\s+[\(\[]?(feat\.?\s|ft\.?\s|official\s|explicit\b|music video|from ["“]|video\]|original mix|lyric video|audio\]).*$"#,with:"",options:.regularExpression)
        return normalized(trimmed)
    }
    // Artist + recording title must agree. A radio cut never silently stands
    // in for a specified remix, mashup or different performer.
    static let byTitle=Dictionary(grouping:releases,by:{titleKey($0.title)})
    static func match(_ title:String,_ artist:String)->SetPick? {
        guard let options=byTitle[titleKey(title)] else{return nil}
        let credits=artist.replacingOccurrences(of:#"(?i)\s*(?:[,;/&×]|\s+x\s+|\s+feat\.?\s+|\s+ft\.?\s+|\s+and\s+)\s*"#,with:"|",options:.regularExpression)
        let names=Set(credits.split(separator:"|").map{normalized(String($0))})
        return options.first {pick in
            let lead=String(pick.artist.split(separator:",")[0])
            return !names.isEmpty && (normalized(artist)==normalized(pick.artist) ||
                   names.contains(normalized(lead)) || lead.contains("&") && normalized(artist)==normalized(lead))
        }
    }
    static func fileMatch(_ file:URL)->SetPick? {
        let name=file.deletingPathExtension().lastPathComponent
        let parts=name.components(separatedBy:" - ")
        if parts.count>1,let pick=match(parts.dropFirst().joined(separator:" - "),parts[0]) {return pick}
        let folder=file.deletingLastPathComponent()
        // Completed albums commonly use "Artist - Album/02 - Title".
        if let artist=folder.lastPathComponent.components(separatedBy:" - ").first,
           let pick=match(name,artist) {return pick}
        return match(name,folder.deletingLastPathComponent().lastPathComponent)
    }
}

struct RecordFilter:Hashable {
    let key:String
    static let all=Self(key:"All tracks"),party=Self(key:"Party"),missing=Self(key:"Needs audio")
    static let hindi="Hindi + Punjabi",iconic="Iconic International"
    var setID:String? {key.hasPrefix("set:") ? String(key.dropFirst(4)):nil}
    var title:String {
        if let sid=setID {return SetPick.showcases.first{$0.0==sid}?.1.components(separatedBy:" · ").first ?? "DJ picks"}
        if key=="Hip-Hop" {return "Rap / Hip-Hop"}
        return key
    }
    var genre:String? {self == .all || self == .party || self == .missing || setID != nil ? nil:key}
    func admits(_ pick:SetPick)->Bool {
        if let sid=setID {return sid==pick.source}
        guard let g=genre else{return self == .missing}
        return pick.genres.contains(g)
    }
    // The same record can sit in several bins. Curate by recording or
    // edition-specific catalog ID. No whole language or artist is admitted.
    static let crossover:Set<String>=[
        "psy|gangnamstyle","psy|gangnamstyle강남스타일mv","psy|gangnamstyle강남스타일",
        "yolandabecoolvrsdcup|wenospeakamericano","panjabimc|mundiantobachke",
        "dalermehndi|tunaktunaktun","amararshi|kalachashma","yoyohoneysingh|lungidance",
        "luisfonsi|despacito","jbalvin|migente","donomar|danzakuduro",
        "daddyyankee|gasolina","farruko|pepas","djsnake|takitaki","badbunny|titimepregunto",
        "badbunny|dakiti","badbunny|meportobonito","badbunny|baileinolvidable"
    ]
    static let featured=[iconic,"Hindi + Punjabi","Hip-Hop","House","Pop","Dance","Latin","R&B","Rock","Afrobeats","Reggaeton","Dancehall"]
    static func options(_ tracks:[Track])->[Self] {
        let names=Set(tracks.flatMap{$0.crates}).union(SetPick.releases.flatMap{$0.genres})
        return [.all,.party]+(featured.filter{names.contains($0)}+names.subtracting(featured).sorted()).map{Self(key:$0)}
    }
}

struct BrowsedRecords {
    var tracks=[Track](),references=[SetPick]()
    var count:Int {tracks.count+references.count}
}

final class RecordPool {
    struct Bookmark:Codable {
        let pick:String?
        var genres:[String]?
        var title:String?,artist:String?
        var iconic:Bool?
    }
    private let store=dataRoot.appendingPathComponent("record-pool.json")
    private(set) var overrides=[String:Bookmark]()
    private(set) var releases=[Int:SetPick]()
    private(set) var outstanding=SetPick.releases
    var choice=RecordFilter.party
    var filterRevision=0
    let partySelection=PartySelection()
    private let writer=DispatchQueue(label:"local.relay.wishlist",qos:.utility)
    private(set) var matching=false,needsRescan=false
    let completed=CompletedMusic()
    private var cache:RowsCache?
    struct RowsCache {
        let revision,sort:Int
        let choice:RecordFilter
        let saved,fresh,video:Bool
        let filmRevision:Int
        let query:String
        let rows:BrowsedRecords
    }
    init() {overrides=decodeLocal([String:Bookmark].self,at:store) ?? [:]}
    func update(_ track:inout Track,assigned:SetPick?=nil){
        guard let file=track.file else{return}
        let note=overrides[file.path]
        let chosen=assigned ?? note?.pick.flatMap{id in SetPick.releases.first{$0.id==id}} ??
                   SetPick.match(track.title,track.genre) ?? SetPick.fileMatch(file)
        if let pick=chosen {
            releases[track.index]=pick
            var tags=track.crates.filter{$0 != "Other"}
            for g in pick.genres where !tags.contains(g) {tags.append(g)}
            track.classifications=tags
        }
        if let genres=note?.genres {track.classifications=genres}
        let matched=RecordFilter.crossover.contains(track.song.record) ||
            chosen?.source=="International" ||
            chosen.map{RecordFilter.crossover.contains(SongIdentity($0.title,$0.artist).record)}==true
        if (note?.iconic ?? matched),!track.crates.contains(RecordFilter.iconic) {
            track.classifications=track.crates.filter{$0 != "Other"}+[RecordFilter.iconic]
        }
    }
    func save(_ track:Track,with pick:SetPick?=nil,genres:[String]?=nil)throws {
        guard let file=track.file else{return}
        var changed=overrides
        let prior=overrides[file.path]
        changed[file.path]=Bookmark(pick:pick?.id ?? prior?.pick,genres:genres ?? prior?.genres,
                                    title:track.title,artist:track.genre,iconic:genres?.contains(RecordFilter.iconic) ?? prior?.iconic)
        let data=try JSONEncoder().encode(changed)
        try data.write(to:store,options:.atomic)
        overrides=changed
    }
    func updateList(_ tracks:[Track],synchronous:Bool=false){
        let local=Set(releases.values.map{$0.id})
        outstanding=SetPick.releases.filter{!local.contains($0.id)}
        filterRevision &+= 1
        guard synchronous || !CommandLine.arguments.contains("--check") else{return}
        let missing=outstanding
        let write: @Sendable ()->Void={
            let url=partyRoot.deletingLastPathComponent().appendingPathComponent("Previews/Needs Audio.md")
            let count=missing.filter{$0.genres.contains(RecordFilter.hindi)}.count
            var list=["# Needs audio","","\(missing.count) songs still need playable files, including \(count) Hindi and Punjabi picks.",
                      "", "Open a title in Apple Music to find the recording. A subscription download stays in Music. Relay can mix a local audio file you have permission to use. Choose Scan Music to match files in Desktop/DJ, Music and Music/Relay Inbox. You can also use Locate next to a row. The list updates when Relay scans your library.",""]
            let queue=missing.filter{$0.source != "International"}
            let searches=queue.map(\.searchText).joined(separator:"\n")+(queue.isEmpty ? "":"\n")
            try? FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try? searches.write(to:url.deletingLastPathComponent().appendingPathComponent("Music Searches.txt"),atomically:true,encoding:.utf8)
            let sections=Dictionary(grouping:missing){$0.reference}
            for key in sections.keys.sorted(){
                list+=["## "+key,"","Song | Artist | Year | Genres","---|---|---:|---"]
                for r in (sections[key] ?? []).sorted(by:{$0.year<$1.year}){
                    list.append("[\(r.title)](\(r.url)) | \(r.artist) | \(r.year) | \(r.genres.joined(separator:", "))")
                }
                list.append("")
            }
            try? list.joined(separator:"\n").write(to:url,atomically:true,encoding:.utf8)
        }
        if synchronous {writer.sync(execute:write)} else{writer.async(execute:write)}
    }
    func browse(_ booth:Booth)->BrowsedRecords {
        let q=booth.search.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        FilmLibrary.shared.refresh()
        let filmRevision=booth.onlyVideo ? FilmLibrary.shared.generation:0
        if let c=cache,c.video==booth.onlyVideo,c.filmRevision==filmRevision,c.revision==filterRevision,c.sort==booth.sortColumn,c.query==q,
           c.choice==choice,c.saved==booth.onlyStars,c.fresh==booth.hidePlayed {return c.rows}
        func matches(_ source:String)->Bool {q.isEmpty || source.localizedStandardContains(q)}
        let pool=booth.filteredLibrary(choice)
        var tracks=pool.filter{$0.file != nil}+pool.filter{$0.file==nil}
        tracks.removeAll{t in
            (booth.onlyVideo && !FilmLibrary.shared.contains(t)) ||
            (booth.onlyStars && !booth.starred.contains(t.key)) ||
            (booth.hidePlayed && booth.played.contains(t.key)) ||
            (!q.isEmpty && !matches(t.genre+" "+t.title+" "+t.crates.joined(separator:" ")))
        }
        var links=booth.onlyStars || booth.onlyVideo ? []:outstanding.filter{pick in
            choice.admits(pick) && (q.isEmpty || matches(pick.artist+" "+pick.title+" "+pick.genres.joined(separator:" ")+" "+String(pick.year)))
        }
        switch booth.sortColumn {
        case 1:
            tracks.sort{$0.title.localizedStandardCompare($1.title) == .orderedAscending}
            links.sort{$0.title.localizedStandardCompare($1.title) == .orderedAscending}
        case 2:
            tracks.sort{$0.genre.localizedStandardCompare($1.genre) == .orderedAscending}
            links.sort{$0.artist.localizedStandardCompare($1.artist) == .orderedAscending}
        case 3:tracks.sort{(booth.lengths[$0.index] ?? 0)<(booth.lengths[$1.index] ?? 0)}
        case 4:tracks.sort{$0.bpm>$1.bpm}
        default:break
        }
        let rows=BrowsedRecords(tracks:tracks,references:links)
        cache=RowsCache(revision:filterRevision,sort:booth.sortColumn,choice:choice,saved:booth.onlyStars,fresh:booth.hidePlayed,video:booth.onlyVideo,filmRevision:filmRevision,query:q,rows:rows)
        return rows
    }
}


extension RecordPool {
    struct Found {
        let file:URL,pick:SetPick?
    }
    static let audioTypes:Set<String>=["mp3","m4a","wav","aiff","aif","flac","aac","caf"]
    static func readable(_ file:URL)->Bool {durationIfReadable(file) != nil}
    static func durationIfReadable(_ file:URL)->Double? {
        guard audioTypes.contains(file.pathExtension.lowercased()),file.isFileURL,
              let f=try? AVAudioFile(forReading:file),f.length>0,f.processingFormat.channelCount>0,
              f.processingFormat.sampleRate>0,
              let sample=AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:256) else{return nil}
        do {
            try f.read(into:sample,frameCount:256)
            guard sample.frameLength>0 else{return nil}
            return Double(f.length)/f.processingFormat.sampleRate
        }catch{return nil}
    }
    // Called on the import queue only. A valid header and a readable
    // opening do not guarantee that the last verse is playable.
    static func checkedAudio(_ file:URL)->Bool {
        guard let f=try? AVAudioFile(forReading:file),
              (1...2).contains(f.processingFormat.channelCount),
              (8000...192000).contains(f.processingFormat.sampleRate),
              (55...620).contains(Double(f.length)/f.processingFormat.sampleRate),
              let chunk=AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:16384)
        else{return false}
        let stamp=TrackAnalysis.stamp(file)
        var total:Int64=0
        do {
            while total < f.length {
                try f.read(into:chunk,frameCount:min(chunk.frameCapacity,AVAudioFrameCount(f.length-total)))
                if chunk.frameLength==0 {break}
                total+=Int64(chunk.frameLength)
            }
        }catch{return false}
        // MP3 and AAC containers can report a partial packet of padding.
        return abs(total-f.length)<=2304 && !stamp.isEmpty && stamp==TrackAnalysis.stamp(file)
    }
    // Re-scan the user's music directories, not their whole drive. No Music
    // account access, purchases, playback, DRM conversion or network requests.
    func discover(in booth:Booth,force:Bool=false){
        guard force, !matching else{return}
        if !force && booth.deferDiscovery {needsRescan=true;return}
        needsRescan=false
        matching=true;completed.check(booth,force:force)
        let known=Set(booth.library.compactMap{$0.file?.standardizedFileURL.path})
        let missing=Set(outstanding.map{$0.id})
        let home=FileManager.default.homeDirectoryForCurrentUser
        let roots=["Music/Music/Media.localized","Music/Music/Media","Music/iTunes/iTunes Media","Desktop/DJ"]
        let show=force
        if show {booth.message="Looking for downloaded files…"}
        DispatchQueue.global(qos:.utility).async { [weak self,weak booth] in
            var matches=[Found](),seen=known,used=Set<String>()
            for relative in roots {
                let directory=home.appendingPathComponent(relative)
                guard let files=FileManager.default.enumerator(at:directory,includingPropertiesForKeys:nil,options:[.skipsPackageDescendants,.skipsHiddenFiles]) else{continue}
                for case let file as URL in files {
                    guard !file.lastPathComponent.hasPrefix("@@"),Self.audioTypes.contains(file.pathExtension.lowercased()),
                          seen.insert(file.standardizedFileURL.path).inserted else{continue}
                    let pick=SetPick.fileMatch(file)
                    guard relative=="Desktop/DJ" || (pick.map{missing.contains($0.id) && !used.contains($0.id)} ?? false),
                          Self.readable(file) else{continue}
                    if let pick {used.insert(pick.id)}
                    matches.append(Found(file:file,pick:pick))
                }
            }
            let found=matches
            DispatchQueue.main.async {
                guard let self,let booth else{return}
                self.matching=false
                if !force && booth.deferDiscovery {self.needsRescan=true;return}
                self.accept(found,in:booth,show:show)
            }
        }
    }
    func accept(_ found:[Found],in booth:Booth,show:Bool=false){
        let count=booth.library.count
        var seen=Set(releases.values.map(\.id))
        for item in found where !booth.library.contains(where:{$0.file==item.file}) {
            if let pick=item.pick,seen.contains(pick.id) {continue}
            let before=booth.library.count
            booth.register(item.file,item.pick?.title,item.pick?.artist ?? "Local file",pick:item.pick)
            if let pick=item.pick,booth.library.count>before,let track=booth.library.last {
                seen.insert(pick.id)
                try? self.save(track,with:pick)
            }
        }
        let n=booth.library.count-count
        if n>0 {
            self.updateList(booth.library)
            booth.updateRequestLibrary();booth.prepareCues();booth.rank()
            booth.arrivals.queue(booth.library.dropFirst(count),at:booth.clock)
            booth.message="Added \(n) local tracks • \(self.outstanding.count) need audio"
        }else if show {booth.message="No new files • \(self.outstanding.count) need audio"}
        booth.needsDisplay=true
    }
}

extension Booth {
    var visibleTracks:[Track] {records.browse(self).tracks}
    var recordCount:Int {records.browse(self).count}
    func filteredLibrary(_ choice:RecordFilter)->[Track] {
        if choice == .missing {return []}
        if let source=choice.setID {return availableTracks.filter{records.releases[$0.index]?.source==source}}
        if let tag=choice.genre {return availableTracks.filter{$0.crates.contains(tag)}}
        return choice == .party ? partyTracks:availableTracks
    }
    var crate:[Track] {partyOnly ? partyTracks:records.partySelection.allowed(library,self)}
    var suggestionCrate:[Track] {
        let source:[Track]
        if records.choice == .missing {source=crate}
        else if records.choice == .party {source=partyTracks}
        else {source=records.partySelection.allowed(filteredLibrary(records.choice),self)}
        return onlyVideo ? source.filter{ FilmLibrary.shared.contains($0) }:source
    }
    func changeRecords(_ filter:RecordFilter) {
        if showSet && assist {
            guard !performingSet,!preparingSet else{return}
            if filter == .missing || filter.setID != nil {closeSetPanel()}
            else {
                let party=filter == .party
                let genres:Set<String>=filter.genre.map{[$0]} ?? []
                if partyOnly != party || genres != setGenres {clearSet();setGenres=genres;partyOnly=party}
            }
        }
        records.choice=filter
        scroll=0;onlyStars=false;hidePlayed=false
        if filter == .all || filter == .missing {onlyVideo=false}
        if filter == .missing || filter == .all {search.stringValue=""}
        if !showSet && !preparingSet && !performingSet && setRows.isEmpty && filter != .missing && filter.setID==nil {
            partyOnly=filter == .party;setGenres=filter.genre.map{[$0]} ?? []
        }
        if filter == .missing || filter.genre != nil || filter.setID != nil {
            let r=records.browse(self)
            message="\(r.tracks.count) playable • \(r.references.count) need audio"
        }else{message=""}
        rank();needsDisplay=true
    }
    @objc private func pickGenre(_ item:NSMenuItem) {
        guard let key=item.representedObject as? String else{return}
        changeRecords(RecordFilter(key:key))
    }
    @objc func rescanRecordPool(){records.discover(in:self,force:true)}
    @objc func revealMissingList(){
        records.updateList(library,synchronous:true)
        NSWorkspace.shared.activateFileViewerSelecting([dataRoot.deletingLastPathComponent().appendingPathComponent("Previews/Needs Audio.md")])
    }
    var displayedChoice:RecordFilter {
        if showSet && assist {return partyOnly ? .party:.all}
        return records.choice
    }
    func recordMenu()->NSMenu {
        let menu=NSMenu(title:"Music")
        menu.autoenablesItems=false
        let disabled=showSet && (performingSet || preparingSet)
        func add(_ filter:RecordFilter,_ name:String?=nil,to m:NSMenu){
            let ready=filteredLibrary(filter).filter{$0.file != nil}.count
            let pending=records.outstanding.filter{filter.admits($0)}.count
            let totals=filter == .missing ? "\(pending)":pending==0 ? "\(ready)":"\(ready)   +\(pending) to add"
            let option=m.addItem(withTitle:(name ?? filter.title)+"     "+totals,action:#selector(pickGenre(_:)),keyEquivalent:"")
            option.isEnabled = !disabled;option.target=self;option.representedObject=filter.key
            if displayedChoice==filter {option.state = .on}
        }
        for f in RecordFilter.options(availableTracks) {
            add(f,to:menu)
            if f == .party {menu.addItem(.separator())}
        }
        menu.addItem(.separator())
        let gigs=menu.addItem(withTitle:"DJ set picks",action:nil,keyEquivalent:"")
        let submenu=NSMenu()
        for (key,name) in SetPick.showcases {add(RecordFilter(key:"set:"+key),name,to:submenu)}
        gigs.submenu=submenu
        add(.missing,"Needs audio",to:menu)
        let refresh=menu.addItem(withTitle:"Scan Music and Desktop/DJ",action:#selector(rescanRecordPool),keyEquivalent:"")
        refresh.target=self;refresh.isEnabled = !records.matching
        let list=menu.addItem(withTitle:"Show download list in Finder",action:#selector(revealMissingList),keyEquivalent:"")
        list.target=self
        return menu
    }
    func drawReference(_ record:SetPick,_ y:Double,_ number:Int,_ artist:Double,_ length:Double,_ load:Double,_ edge:Double) {
        box(R(x:0,y:y,width:edge-14,height:20),number%2==0 ? color(0x212223):color(0x191b1c))
        text(String(record.year),11,y+2,12,muted,70,.left,true)
        text(record.title,91,y+1,14,white,artist-99)
        text(record.artist,artist,y+2,13,muted,length-artist-5)
        let copy=R(x:length+3,y:y,width:load-length-7,height:20)
        pressFace(copy){label("Copy search",copy,12,gold)}
        hits.append((copy,{[unowned self] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(record.searchText,forType:.string)
            self.message="Copied • "+record.searchText
        }))
        for i in 0...1 {
            let r=R(x:load+Double(i)*66,y:y,width:65,height:20)
            pressFace(r){label(i==0 ? "Music ↗":"Locate",r,12,i==0 ? white:gold)}
            hits.append((r,{[unowned self] in
                if i==0,let url=record.appleURL {NSWorkspace.shared.open(url)}
                else {self.add(record)}
            }))
        }
    }
    func genreTagMenu(_ t:Track)->NSMenu {
        let menu=NSMenu()
        let all=Set(RecordFilter.options(availableTracks).compactMap{$0.genre})
            .union(RecordFilter.featured).union(t.crates)
        for genre in all.sorted(){
            let item=menu.addItem(withTitle:genre,action:#selector(tagTrack(_:)),keyEquivalent:"")
            item.tag=t.index;item.target=self;item.representedObject=genre
            if t.crates.contains(genre){item.state = .on}
        }
        return menu
    }
    @objc func tagTrack(_ item:NSMenuItem) {
        guard library.indices.contains(item.tag),let genre=item.representedObject as? String else{return}
        let t=library[item.tag]
        var tags=t.crates
        if tags.contains(genre) {tags.removeAll{$0==genre}}
        else{tags.removeAll{$0=="Other"};tags.append(genre)}
        if tags.isEmpty {tags=["Other"]}
        do {
            try records.save(t,genres:tags)
            library[item.tag].classifications=tags
            records.filterRevision &+= 1;scroll=0;rank();needsDisplay=true
            message=tags.joined(separator:" • ")
        }catch{message="Couldn’t save track genres"}
    }
}
