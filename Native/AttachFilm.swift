import AppKit
import UniformTypeIdentifiers

/// Film prep is an offline process. The transport only sees a finished,
/// independently checked cut when the private catalog is exchanged.
extension Booth {
    var canPrepareFilm:Bool {
        filmJob==nil && !audioInUse && !isBusy && !hasLater && !listening &&
        preview==nil && fullAuto==nil && !preparingSet && !processingLibrary && !splits.busy
    }

    func videoRecord(_ track:Track)->[String:Any]? {
        guard let file=track.file,let duration=track.analysis?.seconds ?? lengths[track.index] else{return nil}
        let key=track.song.record
        return ["index":track.index,"record":key,"artist":track.genre,"title":track.title,
                "file":file.path,"duration":duration,"genres":track.classifications ?? [],
                "token":String(TrackAnalysis.hash(key).prefix(24)),"sha":TrackAnalysis.hash(file.path),
                "bpm":track.bpm,"custom":VideoCue.lookup(track.song)?.forCut(duration).film != nil]
    }

    func filmOption(_ menu:NSMenu,track:Track) {
        guard !FilmLibrary.shared.contains(track) else{return}
        if filmJob != nil {
            menu.addItem(withTitle:"Preparing video…",action:nil,keyEquivalent:"")
            return
        }
        let option=menu.addItem(withTitle:"Attach music video…",action:#selector(chooseFilm(_:)),keyEquivalent:"")
        option.target=self
        option.representedObject=track.key
        option.toolTip="Choose a local video with its original soundtrack. Relay checks it against this edition."
    }

    @objc private func chooseFilm(_ sender:NSMenuItem) {
        guard canPrepareFilm else{message="Attach videos between sets • pause playback and preparation";return}
        guard let key=sender.representedObject as? String,let track=library.first(where:{$0.key==key}),
              let window,track.file != nil else{return}
        let chooser=NSOpenPanel()
        chooser.allowsMultipleSelection=false
        chooser.canChooseDirectories=false
        chooser.canChooseFiles=true
        chooser.prompt="Check video"
        chooser.message="Choose the music video for "+track.title+". Keep its original sound so Relay can match the timing."
        chooser.allowedContentTypes=["mp4","m4v","mov","mkv","webm"].compactMap{UTType(filenameExtension:$0)}
        chooser.beginSheetModal(for:window) { [weak self] response in
            guard let self,response == .OK,let source=chooser.url,source.isFileURL,
                  let current=self.library.first(where:{$0.key==key}),current.file==track.file else{return}
            self.prepareFilm(current,source:source)
        }
    }

    private func prepareFilm(_ track:Track,source:URL) {
        guard canPrepareFilm else{message="Pause playback before attaching a video";return}
        guard !FilmLibrary.shared.contains(track),let row=videoRecord(track),
              let key=row["sha"] as? String,let bytes=try? JSONSerialization.data(withJSONObject:row),
              let data=String(data:bytes,encoding:.utf8) else{message="Check the selected recording first";return}
        let root=dataRoot.deletingLastPathComponent(),fs=FileManager.default
        let python=dataRoot.appendingPathComponent("form/bin/python")
        let script=root.appendingPathComponent("Tools/films/attach.py")
        let camera=LibraryFilm.root.appendingPathComponent("exposures")
        guard fs.isExecutableFile(atPath:python.path),fs.isReadableFile(atPath:script.path),
              fs.isExecutableFile(atPath:camera.path) else {
            message="Install local video tools • Tools/films/README.md"
            return
        }
        let job=Process()
        job.executableURL=python
        job.currentDirectoryURL=root
        job.qualityOfService = .utility
        job.environment=ProcessInfo.processInfo.environment.merging([
            "PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "OPENBLAS_NUM_THREADS":"1","VECLIB_MAXIMUM_THREADS":"1"
        ]){_,v in v}
        job.arguments=["-B","-u",script.path,"--key",key,"--record",data,
                       "--app",Bundle.main.bundlePath,source.path]
        let log=LibraryFilm.root.appendingPathComponent("attach.log")
        do {
            try Data().write(to:log,options:.atomic)
            let output=try FileHandle(forWritingTo:log)
            job.standardOutput=output;job.standardError=output
            job.terminationHandler={ [weak self] task in
                try? output.close()
                let lines=(try? String(contentsOf:log,encoding:.utf8))?.components(separatedBy:.newlines) ?? []
                let reason=lines.last(where:{$0.hasPrefix("Skipped: ")})
                let ready=lines.contains("Film ready")
                let preview=task.terminationStatus==0 && !lines.contains("Film ready, preview pending")
                if ready {FilmLibrary.shared.refresh(wait:true)}
                DispatchQueue.main.async {
                    guard let self,self.filmJob===task else{return}
                    self.filmJob=nil
                    if ready {
                        self.message=(preview ? "Video ready • ":"Video ready • preview pending • ")+track.title
                        self.needsDisplay=true
                    }else{
                        self.message=reason.map{String($0.dropFirst(9).prefix(110))} ?? "Video issue • see .build/films/attach.log"
                    }
                }
            }
            try job.run()
            filmJob=job
            message="Matching video and checking timing • "+track.title
        } catch {message="Could not start the video tools"}
    }
}
