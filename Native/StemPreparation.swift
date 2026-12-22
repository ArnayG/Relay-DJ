import AppKit
import AVFoundation
import Darwin

extension Track {
    var splittable:Bool {
        guard let vocal=stem,let bass=bassMap,bass.stereoReady else{return false}
        return vocal.frames==bass.frames && (analysis?.frames ?? vocal.frames)==vocal.frames
    }
}

final class StemPreparation {
    let queue=DispatchQueue(label:"local.relay.stems-ready",qos:.utility)
    var requested=Set<String>()
    var next=0.0,checking=false,otherWorker=false,all=false
    var process:Process?
    var busy:Bool {process != nil || otherWorker}
    var failed=Set<String>()
    var runningCount=0
    static let workerFile=dataRoot.appendingPathComponent("stems-audio/.worker")
    static func isProcessing()->Bool {
        let fd=open(workerFile.path,O_RDONLY)
        guard fd>=0 else{return false}
        defer{close(fd)}
        if flock(fd,LOCK_SH|LOCK_NB)==0 {flock(fd,LOCK_UN);return false}
        return errno==EWOULDBLOCK
    }
    static func launch(_ targets:[URL],_ booth:Booth,whole:Bool){
        let service=booth.splits
        guard !targets.isEmpty,service.process==nil else{return}
        let plan=PreparationBatch(targets,library:booth.library.compactMap(\.file))
        let files=plan.files
        if let warning=plan.warning {
            service.requested.subtract(plan.skipped)
            booth.message=warning
            if files.isEmpty {if whole {service.all=false};return}
        }
        let root=dataRoot.deletingLastPathComponent()
        let python=dataRoot.appendingPathComponent("stems/bin/python")
        let script=root.appendingPathComponent("Tools/prepare_stems.py")
        guard FileManager.default.isExecutableFile(atPath:python.path),FileManager.default.isReadableFile(atPath:script.path) else{
            service.requested.removeAll();service.all=false
            booth.message="Set up local stems • Tools/analysis-setup.md";return
        }
        let job=Process()
        job.executableURL=python;job.currentDirectoryURL=root
        job.qualityOfService = .utility
        var env=ProcessInfo.processInfo.environment
        for key in ["OMP_NUM_THREADS","OPENBLAS_NUM_THREADS","VECLIB_MAXIMUM_THREADS","MKL_NUM_THREADS"] {env[key]="1"}
        job.environment=env
        job.arguments=["-u",script.path,"--live-cpu","--bass"]+files.map(\.path)
        let log=dataRoot.appendingPathComponent("stem-progress.log")
        do {
            try Data().write(to:log,options:.atomic)
            let output=try FileHandle(forWritingTo:log)
            job.standardOutput=output;job.standardError=output
            job.terminationHandler={ [weak booth] task in
                try? output.close()
                DispatchQueue.main.async {
                    guard let booth else{return}
                    let service=booth.splits
                    if service.process===task {service.process=nil;if whole {service.all=false}}
                    if task.terminationStatus != 0 && !Self.isProcessing() {
                        for f in files {service.requested.remove(f.path)}
                        booth.message="Stem job stopped • see stem-progress.log"
                    }else if task.terminationStatus==0,let warning=plan.warning {booth.message=warning}
                    service.next=0
                    booth.pollSplits(force:true)
                }
            }
            try job.run();service.process=job;service.all=whole
        }catch{
            service.requested.removeAll();booth.message="Could not start separation • see stem-progress.log"
        }
    }
}

extension Booth {
    var splitCount:Int {library.reduce(0){$0+($1.splittable ? 1:0)}}
    var localCount:Int {library.reduce(0){$0+($1.file==nil ? 0:1)}}
    var waitingForParts:[Int] {decks.indices.filter{!decks[$0].stems.ready}}
    @objc func splitAll(){
        let targets=library.filter{!$0.splittable}.compactMap(\.file)
        guard !targets.isEmpty else{message="All \(localCount) songs split";pollSplits(force:true);return}
        if processingLibrary || splits.busy || StemPreparation.isProcessing() {
            message="Splitting \(splitCount)/\(localCount) • already running"
            splits.all=true;return
        }
        message="Splitting \(splitCount)/\(localCount) songs"
        StemPreparation.launch(targets,self,whole:true)
    }
    func splitDecks(_ indices:[Int]){
        let waiting=indices.filter{decks.indices.contains($0) && !decks[$0].stems.ready && !loading.contains($0)}
        let tracks=waiting.compactMap{decks[$0].track}
        let files=tracks.compactMap(\.file)
        guard !files.isEmpty else{message="Load a local song to split it";return}
        for file in files {splits.requested.insert(file.path);splits.failed.remove(file.path)}
        let names=waiting.map{$0==0 ? "A":"B"}.joined(separator:" + ")
        message="Splitting "+names+" • "+tracks[0].title
        // The local queue accepts only references to its known input files.
        // A press during a library pass raises these songs to the front.
        let hint=dataRoot.appendingPathComponent("stem-priority.json")
        try? JSONEncoder().encode(files.map(\.path)).write(to:hint,options:.atomic)
        let missing=tracks.filter{!$0.splittable}.compactMap(\.file)
        if !missing.isEmpty && !StemPreparation.isProcessing() && splits.process==nil && !processingLibrary {
            StemPreparation.launch(missing,self,whole:false)
        }
        pollSplits(force:true);needsDisplay=true
    }

    // Discover prepared parts without changing the read head, speed, EQ,
    // hot cues or waveform on either deck. Never put an old async result on
    // top of a replacement track. File inspection and PCM work stay off UI.
    func pollSplits(force:Bool=false) {
        guard !splits.checking,force || (clock>=splits.next && !CommandLine.arguments.contains("--check")) else{return}
        let todo=library.filter{$0.file != nil && !$0.splittable}
        let decksToFill=waitingForParts.compactMap { i -> (Int,Track,AVAudioPCMBuffer)? in
            let d=decks[i]
            guard !loading.contains(i),let t=d.track,t.file != nil,!splits.failed.contains(t.key),let b=d.buffer else{return nil}
            let snapshot=library.indices.contains(t.index) && library[t.index].key==t.key ? library[t.index]:t
            return (i,snapshot,b)
        }
        splits.next=clock+(splits.busy || !splits.requested.isEmpty ? 2.6:9.5)
        if !force && todo.isEmpty && decksToFill.isEmpty && !splits.busy && !libraryQueued {return}
        splits.checking=true
        splits.queue.async { [weak self] in
            let worker=StemPreparation.isProcessing()
            var updates=[Int:Track]()
            for var t in todo {
                guard let file=t.file else{continue}
                if t.stem==nil {t.stem=VocalStem.find(file,in:dataRoot)}
                if t.bassMap?.stereoReady != true {t.bassMap=BassMap.read(file,in:dataRoot)}
                if t.splittable {updates[t.index]=t}
            }
            let banks=decksToFill.compactMap { (i,t,b) -> (Int,Track,AVAudioPCMBuffer,SongParts?)? in
                let ready=updates[t.index] ?? t
                guard ready.splittable else{return nil}
                return (i,ready,b,SongParts.prepare(ready,b))
            }
            let found=updates
            DispatchQueue.main.async { [weak self] in
                guard let self else{return}
                let service=self.splits
                service.checking=false;service.otherWorker=worker
                for (id,t) in found where self.library.indices.contains(id) && self.library[id].key==t.key {
                    self.library[id].stem=t.stem;self.library[id].bassMap=t.bassMap
                    self.stamps[id]=nil;service.requested.remove(t.key)
                }
                var ready=[String]()
                for (i,t,b,parts) in banks {
                    let d=self.decks[i]
                    guard d.buffer===b,d.track.key==t.key,!self.loading.contains(i),!d.stems.ready else{continue}
                    guard let parts,d.stems.attach(parts,to:b) else{service.failed.insert(t.key);continue}
                    d.track.stem=t.stem;d.track.bassMap=t.bassMap
                    service.requested.remove(t.key);ready.append(i==0 ? "A":"B")
                }
                if !ready.isEmpty {
                    self.message=ready.joined(separator:" + ")+" split • "+(self.canMashup ? "Mashup ready":"Stem controls ready")
                }
                if !found.isEmpty || !ready.isEmpty {
                    self.pickWorker.invalidate()
                    if !self.isBusy && !self.performingSet {
                        if !self.chosen {self.recommend()}
                        self.rank()
                    }
                }
                if !service.busy && self.libraryQueued {
                    self.libraryQueued=false;self.processingLibrary=false;self.libraryStep=nil
                    self.processLibrary()
                }else if !service.busy && !self.processingLibrary && service.all {
                    service.all=false
                    if !self.library.allSatisfy({$0.file==nil || $0.splittable}) {self.splitAll()}
                }else if !service.busy && !self.processingLibrary && !service.requested.isEmpty {
                    // A second deck requested during a one-track operation.
                    let pending=self.library.filter{service.requested.contains($0.key) && !$0.splittable}.compactMap(\.file)
                    service.requested.removeAll()
                    if !pending.isEmpty {StemPreparation.launch(pending,self,whole:false)}
                }
                self.needsDisplay=true
            }
        }
    }
}
