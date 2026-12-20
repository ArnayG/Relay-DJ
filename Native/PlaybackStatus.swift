import Foundation

// This app owns the playback marker. Helpers voluntarily yield while it is
// fresh. An interrupted launch cannot leave them paused indefinitely.
final class PlaybackStatus {
    private let queue=DispatchQueue(label:"local.relay.musicstatus",qos:.utility)
    private let activity=dataRoot.appendingPathComponent("on-air")
    private let history=dataRoot.appendingPathComponent("listening-history.json")
    private let check=CommandLine.arguments.contains("--check")
    private var last=0.0
    private var pendingBrowse:DispatchWorkItem?
    struct Session:Codable {
        var played=[String](),moves=[Int](),at=Date(),shown:[String]?
    }
    func restore()->Session {
        if !check,let session=decodeLocal(Session.self,at:history),abs(session.at.timeIntervalSinceNow)<8*3600 {
            return session
        }
        return Session()
    }
    func update(_ now:Double,playing:Bool) {
        guard !check else{return}
        if playing {
            guard now-last>=0.9 else{return}
            last=now
            queue.async { [activity] in
                let fm=FileManager.default
                if fm.fileExists(atPath:activity.path) {
                    try? fm.setAttributes([.modificationDate:Date()],ofItemAtPath:activity.path)
                }else{try? Data("Relay".utf8).write(to:activity,options:.atomic)}
            }
        }else if last != 0 {
            last=0
            queue.async { [activity] in
                // Age this process's marker. Don't remove or modify any
                // source recording, even when preparation is cancelled.
                try? FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSince1970:1)],ofItemAtPath:activity.path)
            }
        }
    }
    func save(_ played:Set<String>,_ moves:[Int],_ shown:[String],browsing:Bool=false){
        guard !check else{return}
        // A flick can reveal several rows in one gesture. Keep the newest
        // snapshot, even with both decks paused. Plays and resets save now.
        pendingBrowse?.cancel();pendingBrowse=nil
        let stamp=Date()
        let write=DispatchWorkItem { [history] in
            let session=Session(played:played.sorted(),moves:moves,at:stamp,shown:Array(shown.suffix(40)))
            do {try JSONEncoder().encode(session).write(to:history,options:.atomic)}
            catch {NSLog("Could not save Relay history: %@",error.localizedDescription)}
        }
        if browsing {
            pendingBrowse=write
            queue.asyncAfter(deadline:.now()+0.20,execute:write)
        }else {queue.async(execute:write)}
    }
}

extension Booth {
    @objc func newHistory(){
        played.removeAll();recentMoves.removeAll();audibleFor.removeAll()
        hidePlayed=false;shortlist.reset(clearHistory:true);pickWorker.invalidate();scroll=0
        liveUpdates.save(played,recentMoves,shortlist.shown)
        rank();message="Play history cleared for a new set";needsDisplay=true
    }
    var audioInUse:Bool {
        performingSet || sampler.hasVoices || jog != nil || recorder.recording || decks.contains{$0.running} ||
            audition.isPlaying || pitchPads.contains{$0.lit != nil}
    }
    var deferDiscovery:Bool {
        audioInUse || preparingSet || isBusy || hasLater || !loading.isEmpty ||
            listening || preview != nil || drag != nil
    }
    func trackPlayback(){
        let now=clock
        liveUpdates.update(now,playing:audioInUse)
        let dt=clamp(now-lastPlaybackCheck,0,0.15)
        lastPlaybackCheck=now
        var changed=false
        if let mix=auto {
            if activeTransition==nil && clock>=mix.at+mix.len*0.8 {
                activeTransition=mix.kind
                recentMoves=Array((recentMoves+[mix.kind]).suffix(24));changed=true
            }
        } else {activeTransition=nil}
        for i in 0...1 {
            let d=decks[i]
            guard d.running,d.track.file != nil,!played.contains(d.track.key),preview != i,
                  d.programGain+d.insert.volume>0.055,d.level>0.004,
                  engine.mainMixerNode.outputVolume>0 || CommandLine.arguments.contains("--check") else{continue}
            // A rendered intro can still contain almost exclusively the old song.
            if let e=d.edit,d.renderPosition<e.unit*e.beats*0.65 {continue}
            let key=d.track.key
            audibleFor[key,default:0]+=dt
            if audibleFor[key,default:0]>=8 {
                played.insert(key);changed=true
            }
        }
        if changed {liveUpdates.save(played,recentMoves,shortlist.shown);lastRank=0}
    }
}
