import AppKit

extension Booth {
    @objc func showSetBuilder(){openSetPanel()}
    @objc func revealPerformances(){
        do {
            try FileManager.default.createDirectory(at:SavedSet.root,withIntermediateDirectories:true)
            NSWorkspace.shared.open(SavedSet.root)
        }catch {message="Could not open Performances"}
    }
    private struct LibraryStep:Decodable {
        let pid:Int32,name:String,completed:Int,total:Int
    }
    private func readLibraryStep(_ job:Process){
        guard processingLibrary,speechJob===job,job.isRunning else{return}
        let stage=dataRoot.appendingPathComponent("library-stage.json")
        let worker=job.processIdentifier
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+1.5) { [weak self] in
            let step=decodeLocal(LibraryStep.self,at:stage)
            DispatchQueue.main.async {
                guard let self,self.processingLibrary,self.speechJob===job else{return}
                if let step,step.pid==worker {
                    let status=step.name+(step.total>0 && step.completed>0 ? "   \(step.completed)/\(step.total)":"")
                    if self.libraryStep != status {
                        if step.name=="Aligning words" && self.libraryStep?.hasPrefix(step.name) != true {self.prepareCues()}
                        self.libraryStep=status
                    }
                }
                self.readLibraryStep(job)
            }
        }
    }
    @objc func processLibrary(){processRecordings(nil)}
    private func processRecordings(_ batch:Set<String>?){
        guard speechJob==nil,!processingLibrary else{message="Library processing is already running";return}
        if splits.busy || StemPreparation.isProcessing() {
            if batch != nil {return}
            processingLibrary=true;libraryQueued=true
            libraryStep="Library queued • completing stem separation"
            pollSplits(force:true)
            return
        }
        prepareCues()
        let root=dataRoot.deletingLastPathComponent()
        let python=dataRoot.appendingPathComponent("stems/bin/python")
        let file=root.appendingPathComponent("Tools/prepare_library.py")
        guard FileManager.default.isExecutableFile(atPath:python.path),FileManager.default.isReadableFile(atPath:file.path) else{
            message="Install the local stem tools • Tools/transcribe.md"
            return
        }
        let originals=library.compactMap{$0.file?.path}.filter{batch?.contains($0) ?? true}
        guard !originals.isEmpty else{message="Import local recordings first";return}
        let job=Process()
        job.currentDirectoryURL=root;job.executableURL=python
        job.arguments=["-u",file.path]+originals
        job.qualityOfService = .utility
        let log=dataRoot.appendingPathComponent("library-progress.log")
        do {
            try Data().write(to:log,options:.atomic)
            let out=try FileHandle(forWritingTo:log)
            job.standardOutput=out;job.standardError=out
            job.terminationHandler={ [weak self] task in
                try? out.close()
                DispatchQueue.main.async {
                    guard let self,self.speechJob===task else{return}
                    self.speechJob=nil;self.processingLibrary=false;self.libraryStep=nil
                    // A busy process lock can be retried. Broken inputs need
                    // explicit retry through Prepare Library, never a hot loop.
                    if task.terminationStatus != 2 {self.arrivals.finish(Set(originals))}
                    else {self.arrivals.next=self.clock+60}
                    self.pollSplits(force:true);self.refreshWordsAsync();self.prepareCues();self.rank()
                    let n=self.splitCount
                    if task.terminationStatus==0 {
                        self.message="Library prepared • checking the updated cues"
                        self.alternatives.afterPreparation(self)
                    }
                    else if task.terminationStatus==130 || task.terminationReason == .uncaughtSignal {
                        self.message="Preparation stopped • finished tracks kept"
                    }
                    else if let line=try? String(contentsOf:log,encoding:.utf8),line.contains("already running") {
                        self.message="Library prep is already running"
                    }else{self.message="Prepared \(n) stems • check library-progress.log"}
                }
            }
            try job.run();speechJob=job;processingLibrary=true
            libraryStep="Checking prepared files…";readLibraryStep(job)
            message="Preparing stems, beats, drops and lyrics…"
        }catch{
            arrivals.next=clock+180
            message="Could not start local vocal preparation"
        }
    }
    @objc func stopProcessingLibrary(){
        let queued = !arrivals.pending.isEmpty
        arrivals.clear()
        if queued {message="Cancelled pending imports • finished tracks kept"}
        if libraryQueued {
            libraryQueued=false;processingLibrary=false;libraryStep=nil
            message="Library queue canceled • existing separation continues";return
        }
        if let job=splits.process,job.isRunning {
            splits.requested.removeAll();splits.all=false
            job.terminate();message="Stopping separation • completed tracks kept";return
        }
        guard processingLibrary,let speechJob,speechJob.isRunning else{return}
        speechJob.terminate();libraryStep="Stopping library preparation…"
    }
    func performanceMenu()->NSMenuItem {
        let item=NSMenuItem(),list=NSMenu(title:"Performance")
        func add(_ title:String,_ action:Selector,_ key:String=""){
            let entry=list.addItem(withTitle:title,action:action,keyEquivalent:key)
            entry.target=self
        }
        add("Prepare Set…",#selector(showSetBuilder),"s")
        add("Show Saved Performances",#selector(revealPerformances))
        add("Audio Check…",#selector(showAudioCheck))
        add("Restore Hidden Songs…",#selector(showHiddenMenu))
        add("Clear Play History for a New Set",#selector(newHistory))
        list.addItem(.separator())
        let automatic=list.addItem(withTitle:"Prepare New Tracks When Idle",action:#selector(toggleArrivalPrep(_:)),keyEquivalent:"")
        automatic.state=arrivals.enabled ? .on:.off
        automatic.target=self
        add("Split All Songs",#selector(splitAll))
        add("Prepare Library • Stems, Beats, Drops and Lyrics",#selector(processLibrary))
        add("Stop Library Preparation",#selector(stopProcessingLibrary))
        add("Import Local VirtualDJ Lyrics",#selector(importDJLyrics))
        item.submenu=list;return item
    }
}

// A batch is the set of newly registered paths only. Coalesce multiple
// completions, persist the wait across restarts and intersect it with the
// current, playable library before handing anything to a model.
final class ArrivalQueue {
    private let store:UserDefaults?
    private(set) var pending:Set<String>
    private(set) var enabled:Bool
    var next=0.0
    init(store:UserDefaults? = CommandLine.arguments.contains("--check") ? nil:.standard) {
        self.store=store
        enabled=store?.object(forKey:"booth.prepareArrivals") as? Bool ?? true
        pending=Set(store?.stringArray(forKey:"booth.pendingArrivals") ?? [])
    }
    func setEnabled(_ value:Bool){
        enabled=value;store?.set(value,forKey:"booth.prepareArrivals")
        if !value {clear()}
    }
    func queue(_ tracks:ArraySlice<Track>,at now:Double){
        guard enabled else{return}
        pending.formUnion(tracks.compactMap{$0.file?.path})
        store?.set(pending.sorted(),forKey:"booth.pendingArrivals")
        next=now+10
    }
    func finish(_ paths:Set<String>){
        pending.subtract(paths)
        store?.set(pending.sorted(),forKey:"booth.pendingArrivals")
    }
    func clear(){finish(pending)}
}

extension Booth {
    @objc func toggleArrivalPrep(_ sender:NSMenuItem){
        arrivals.setEnabled(!arrivals.enabled)
        sender.state=arrivals.enabled ? .on:.off
        message=arrivals.enabled ? "New imports will be prepared when idle":"Automatic preparation off"
    }
    func prepareArrivals(){
        arrivals.next=clock+12
        guard !CommandLine.arguments.contains("--check"),!deferDiscovery,!processingLibrary,
              speechJob==nil,!splits.busy,!CueLibrary.shared.running,arrivals.enabled else{return}
        let local=Set(availableTracks.compactMap{$0.file?.path})
        arrivals.finish(arrivals.pending.subtracting(local))
        guard !arrivals.pending.isEmpty else{return}
        let executable=dataRoot.appendingPathComponent("stems/bin/python").path
        let script=dataRoot.deletingLastPathComponent().appendingPathComponent("Tools/prepare_library.py").path
        guard FileManager.default.isExecutableFile(atPath:executable),FileManager.default.isReadableFile(atPath:script)
        else{arrivals.next=clock+180;return}
        processRecordings(arrivals.pending)
    }
}
