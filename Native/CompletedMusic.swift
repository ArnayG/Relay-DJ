import AppKit
import AudioToolbox

// Read metadata only from audio in an existing local folder. Nothing here
// connects to a file sharing client, changes its settings or sends a query.
struct FileCredits {
    var title:String="",artist:String=""
    static func read(_ url:URL)->Self {
        var f:AudioFileID?
        guard AudioFileOpenURL(url as CFURL,.readPermission,0,&f)==noErr,let f else{return Self()}
        defer {AudioFileClose(f)}
        var ptr:Unmanaged<CFDictionary>?
        var size=UInt32(MemoryLayout.size(ofValue:ptr))
        guard AudioFileGetProperty(f,kAudioFilePropertyInfoDictionary,&size,&ptr)==noErr,
              let tags=ptr?.takeRetainedValue() as? [String:Any] else{return Self()}
        return Self(title:tags["title"] as? String ?? "",artist:tags["artist"] as? String ?? "")
    }
}
extension SetPick {
    var searchText:String {
        let lead=artist.components(separatedBy:", ").first ?? artist
        return lead+" "+title
    }
    // Match the recording, including any version explicitly requested. A
    // misleading tag or a compilation with the same title isn't a match.
    static func checkedMatch(_ url:URL,_ credits:FileCredits)->SetPick? {
        let tagged=credits.title.trimmingCharacters(in:.whitespacesAndNewlines)
        let artist=credits.artist.trimmingCharacters(in:.whitespacesAndNewlines)
        let raw=url.deletingPathExtension().lastPathComponent
        func qualifiers(_ name:String)->Set<String> {
            let tokens=name.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:nil)
                .lowercased().split(whereSeparator:{!$0.isLetter}).map{String($0)}
            return Set(tokens).intersection(["acoustic","cover","mashup","bootleg","karaoke","instrumental","tribute","remix","refix","nightcore","slowed","sped","live","rework","edit","medley","acapella","remake","megamix","rerecorded"])
        }
        var candidate:SetPick?
        if !tagged.isEmpty && !artist.isEmpty {
            let title=tagged.replacingOccurrences(of:#"(?i)\s*[\(\[](original version|original mix|album version)[\]\)]\s*$"#,with:"",options:.regularExpression)
            candidate=match(title,artist)
        }else{
            candidate=fileMatch(url)
            if let c=candidate {
                if !artist.isEmpty && match(c.title,artist)?.id != c.id {return nil}
                if !tagged.isEmpty && titleKey(c.title) != titleKey(tagged) {return nil}
            }
        }
        guard let c=candidate,qualifiers(raw+" "+tagged).isSubset(of:qualifiers(c.title+" "+c.artist)) else{return nil}
        return c
    }
}

// A periodic check looks only in the completed directory, never in partials.
// The utility queue remembers unchanged files, including non-matches.
final class CompletedMusic {
    static let directory="Music/Relay Inbox"
    private struct Result {
        let size:Int,modified:Date,pick:SetPick?
    }
    private var known=[String:Result]()
    private(set) var reading=false
    private(set) var pendingCount=0
    private var next=0.0
    private let queue=DispatchQueue(label:"local.relay.completed",qos:.utility)
    func matches(in directory:URL,missing:Set<String>,excluding:Set<String>,now:Date=Date())->[RecordPool.Found] {
        guard !missing.isEmpty else{return []}
        let keys:[URLResourceKey]=[.isRegularFileKey,.fileSizeKey,.contentModificationDateKey,.isSymbolicLinkKey,.creationDateKey]
        guard let e=FileManager.default.enumerator(at:directory,includingPropertiesForKeys:keys,options:[.skipsPackageDescendants,.skipsHiddenFiles]) else{return []}
        let rejected=decodeLocal([String:[Int64]].self,at:dataRoot.appendingPathComponent("rejected-music.json")) ?? [:]
        var results=[String:RecordPool.Found](),seen=Set<String>()
        for case let file as URL in e {
            guard RecordPool.audioTypes.contains(file.pathExtension.lowercased()),!file.lastPathComponent.hasPrefix("@@"),
                  !excluding.contains(file.path),
                  let info=try? file.resourceValues(forKeys:Set(keys)),info.isRegularFile==true,
                  info.isSymbolicLink==false,let size=info.fileSize,size>=500_000,size<=512*1024*1024,
                  let date=info.contentModificationDate,
                  now.timeIntervalSince(max(date,info.creationDate ?? date))>=4 else{continue}
            let path=file.path
            if let invalid=rejected[path],invalid.count==2,invalid[0]==Int64(size),
               abs(Double(invalid[1])/1e9-date.timeIntervalSince1970)<0.00001 {continue}
            seen.insert(path)
            let found:SetPick?
            if let cache=known[path],cache.size==size,cache.modified==date {
                found=cache.pick
            }else{
                found=autoreleasepool {
                    guard let pick=SetPick.checkedMatch(file,FileCredits.read(file)),
                          RecordPool.checkedAudio(file) else{return nil}
                    return pick
                }
                known[path]=Result(size:size,modified:date,pick:found)
            }
            guard let pick=found,missing.contains(pick.id) else{continue}
            if let existing=results[pick.id] {
                let quality=["flac":4,"wav":4,"aif":4,"aiff":4,"m4a":3,"mp3":2]
                if (quality[file.pathExtension.lowercased()] ?? 1)<=(quality[existing.file.pathExtension.lowercased()] ?? 1) {continue}
            }
            results[pick.id]=RecordPool.Found(file:file,pick:pick)
        }
        known=known.filter{seen.contains($0.key)}
        return results.values.sorted{$0.file.path<$1.file.path}
    }
    func check(_ booth:Booth,force:Bool=false) {
        guard !reading,force || (booth.clock>=next && !CommandLine.arguments.contains("--check")) else{return}
        // An automatic check is cheap to retry after the performance.
        // Keep explicit user imports available while either deck is live.
        if !force && booth.deferDiscovery {next=booth.clock+3;return}
        next=booth.clock+18
        let missing=Set(booth.records.outstanding.map(\.id))
        guard !missing.isEmpty else{return}
        reading=true
        let excluding=Set(booth.library.map(\.key))
        let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(Self.directory)
        queue.async { [weak booth] in
            let available=self.matches(in:root,missing:missing,excluding:excluding)
            DispatchQueue.main.async {
                self.reading=false
                guard let booth else{return}
                self.pendingCount=0
                guard !available.isEmpty else{return}
                if (!force && booth.deferDiscovery) || booth.performingSet || booth.preparingSet || booth.isBusy {
                    self.pendingCount=available.count;self.next=booth.clock+3;return
                }
                booth.records.accept(available,in:booth)
            }
        }
    }
}
