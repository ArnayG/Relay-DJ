import AppKit
import AVFoundation

/// A second, musically distinct landing verified on the isolated instruments.
/// It changes nothing until the DJ chooses a temporary cue or saves a marker.
struct AlternateDrop:Decodable,Equatable {
    let file,stamp,bankStamp,beatDigest,sectionDigest,originalKind:String
    let frames:Int,bpm,grid,originalAt,at,offset:Double
    let reasons:[String]
    var reason:String {
        reasons.map {s in
            switch s {case "stronger":return "Stronger drop";case "drums":return "Drum return";default:return "Instrumental opening"}
        }.joined(separator:" + ")
    }
    func valid(_ track:Track,bank:String?,marker:LandingCue?)->Bool {
        guard let a=track.analysis,let url=track.file,let original=marker,let t=original.at,
              stamp==a.stamp,bank==bankStamp,file==TrackAnalysis.hash(url.path),original.file==file,
              frames==a.frames,a.manualGrid != true,track.bpm==bpm,bpm==a.bpm,grid==a.grid,bpm>0,
              original.kind==originalKind,abs(originalAt-t)<0.001,original.sectionDigest==sectionDigest,
              original.beatDigest==beatDigest,beatDigest.count==64,sectionDigest.count==64,
              at.isFinite,originalAt>=0,offset>0,abs(at-originalAt-offset)<0.001,
              at>originalAt+16*60/bpm,at+16*60/bpm<a.seconds,
              !reasons.isEmpty,reasons.count<=3,Set(reasons).count==reasons.count,
              reasons.allSatisfy({["stronger","drums","instrumental"].contains($0)}) else{return false}
        return true
    }
    static func excerpt(_ source:AVAudioPCMBuffer,at:Double,beat:Double)->AVAudioPCMBuffer? {
        guard at.isFinite,beat.isFinite,at>0,beat>0,beat<2,source.format==stereo,let samples=source.floatChannelData else{return nil}
        let len=Double(source.frameLength)/rate
        guard at<len else{return nil}
        let start=Int(max(0,(at-4*beat)*rate)),end=min(Int(source.frameLength),Int((at+8*beat)*rate))
        guard end>start,let out=AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:AVAudioFrameCount(end-start)),
              let channels=out.floatChannelData else{return nil}
        out.frameLength=out.frameCapacity
        for side in 0...1 {channels[side].update(from:samples[side]+start,count:end-start)}
        return out
    }
}

final class AlternateLibrary {
    private struct Report:Decodable {
        let version,rate:Int,purpose:String,picks:[AlternateDrop]
    }
    private let file=dataRoot.appendingPathComponent("drop-alternates.json")
    private var rows=[String:AlternateDrop]()
    private var generation=0
    init(){load()}
    private func load(){
        rows.removeAll()
        guard let size=try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<4*1024*1024,
              let report=decodeLocal(Report.self,at:file),report.version==1,report.rate==44100,
              report.purpose=="secondary_drop_choices" else{return}
        var seen=Set<String>()
        for row in report.picks {
            rows[row.file]=seen.insert(row.file).inserted ? row:nil
        }
    }
    func find(_ t:Track)->AlternateDrop? {
        guard !rows.isEmpty,let file=t.file,let row=rows[TrackAnalysis.hash(file.path)],
              row.valid(t,bank:CueLibrary.shared.analysisBank(t),marker:LandingCue.read(t)) else{return nil}
        return row
    }
    /// The native bank is rewritten after the offline beat/section job ends.
    /// Do this one extra scan only on an explicit Prepare Library request.
    func afterPreparation(_ booth:Booth) {
        generation &+= 1
        checkWhenIdle(booth,generation)
    }
    private func checkWhenIdle(_ booth:Booth,_ ticket:Int){
        guard ticket==generation,!booth.processingLibrary else{return}
        if CueLibrary.shared.running || booth.deferDiscovery {
            DispatchQueue.main.asyncAfter(deadline:.now()+2) { [weak self,weak booth] in
                if let booth {self?.checkWhenIdle(booth,ticket)}
            }
            return
        }
        let root=dataRoot.deletingLastPathComponent()
        let python=dataRoot.appendingPathComponent("form/bin/python"),script=root.appendingPathComponent("Tools/drop_alternates.py")
        guard FileManager.default.isExecutableFile(atPath:python.path),FileManager.default.isReadableFile(atPath:script.path) else{return}
        let job=Process()
        job.currentDirectoryURL=root;job.executableURL=python;job.qualityOfService = .background
        job.arguments=["-B",script.path,"--output",file.path]
        job.standardOutput=FileHandle.nullDevice;job.standardError=FileHandle.nullDevice
        job.terminationHandler={ [weak self,weak booth] proc in
            DispatchQueue.main.async {
                guard let self,let booth,ticket==self.generation else{return}
                guard proc.terminationStatus==0 else{NSLog("Alternate drop analysis stopped");return}
                self.load()
                for d in booth.decks where d.track != nil {
                    d.alternate=self.find(d.track)
                }
                booth.needsDisplay=true
            }
        }
        do {try job.run()}catch{NSLog("Alternate drop analysis unavailable")}
    }
}

extension Booth {
    private struct DropChoice {
        let deck:Int,key:String,pick:AlternateDrop
        let route:TrialOutput
    }
    func appendAlternates(_ menu:NSMenu,_ side:Int){
        guard let alt=decks[side].alternate else{return}
        let choice=DropChoice(deck:side,key:decks[side].track.key,pick:alt,route:trialOutput)
        menu.addItem(.separator())
        menu.addItem(withTitle:"ALT   "+timeString(alt.at)+"   •   "+alt.reason,action:nil,keyEquivalent:"")
        func item(_ title:String,_ tag:Int){
            let row=menu.addItem(withTitle:title,action:#selector(useAlternative(_:)),keyEquivalent:"")
            row.target=self;row.representedObject=choice;row.tag=tag
        }
        let hear=choice.route == .main ? "Hear on main":(choice.route == .choose ? "Choose OUT to hear":"Hear in headphones")
        item(hear+"   •   Original "+alt.originalKind+"   "+timeString(alt.originalAt),0)
        item(hear+"   •   Later entry   "+timeString(alt.at),1)
        if !decks[side].running && pickLock==nil {item("Cue here for this mix",2)}
        if !performingSet,!isBusy,!hasLater,CueLibrary.shared.correctedDrop(decks[side].track) != alt.at {
            item("Save as drop   •   Keep manual pads",3)
        }
    }
    @objc private func useAlternative(_ item:NSMenuItem){
        guard let command=item.representedObject as? DropChoice,decks.indices.contains(command.deck) else{return}
        let i=command.deck,d=decks[i],alt=command.pick
        guard d.track.key==command.key,!loading.contains(i),d.alternate==alt,
              alternatives.find(d.track)==alt,!performingSet,!isBusy,!hasLater else{
            message="The mix has changed • reopen the cue menu";return
        }
        switch item.tag {
        case 0,1:
            let path=command.route
            if path == .choose {stopListen();audition.selectOutput();return}
            guard path==trialOutput else{message="Output changed • check OUT and try again";return}
            guard !d.stems.changed else{message="Press ALL to preview the full song";return}
            let moment=item.tag==0 ? alt.originalAt:alt.at
            guard let buffer=AlternateDrop.excerpt(d.buffer,at:moment,beat:d.beat) else{return}
            stopListen()
            do {
                try audition.play(buffer,rehearsalOnMain:path == .main,side:SongSide(d))
                message=(path == .main ? "Main":"Headphones")+" • "+timeString(moment)+" / 1 bar before, 2 after"
            }catch{message=error.localizedDescription}
        case 2:
            guard !d.running,pickLock==nil else{message="Pause this deck before cueing";return}
            cancel();d.loopStart=nil;d.cue=alt.at;d.manualCue=true;d.seek(d.cue,play:false)
            active=i;recommend(reset:false);message="Cue "+timeString(d.cue)+" for this mix • pads unchanged"
        case 3:setDropMarker(d.track,alt.at)
        default:return
        }
        needsDisplay=true
    }
}
