import AppKit
import Darwin

// A fresh stat avoids Foundation's cached modification dates and doesn't open
// or read the recordings on routine passes over an unchanged library.
struct LyricFile {
    let date:Double,size:Int
    init(_ url:URL) {
        var info=stat()
        let status=url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else{return -1}
            return fstatat(AT_FDCWD,path,&info,0)
        }
        date=status==0 ? Double(info.st_mtimespec.tv_sec)+Double(info.st_mtimespec.tv_nsec)*1e-9 : 0
        size=status==0 ? Int(info.st_size):0
    }
}

// The worker receives value snapshots only. It never consults a deck, a view
// or a player while checking timestamps, reading JSON or rebuilding indexes.
struct LyricScan {
    let tracks:[Track],lengths:[Int:Double],offsets:[String:Double]
    let stamps:[Int:String],transcripts:[Int:[Word]],root:URL,preferences:[String:String]
    var drifts=[String:Double]()

    struct Update {
        let index:Int,stamp:String,stem:VocalStem?,source:String
        let display:[Word],timeline:WordTimeline,captions:[Caption],words:[Word],indexByToken:[String:[Word]]
        let romanWords:[Word]?,romanLines:[Caption]?
        let passages:[Caption]?,romanPassages:[Caption]?
        let acoustic:Bool
    }
    struct Batch {
        var changes=[Update](),bass=[Int:BassMap]()
        var wordplay:Wordplay?
    }

    func read(checkBass:Bool)->Batch {
        let roman=RomanLyrics(root:root)
        let folder=root.appendingPathComponent("speech")
        let cache=folder.appendingPathComponent("virtualdj.json")
        let importedDate=LyricFile(cache).date
        var imported:[String:ImportedLyrics]?,batch=Batch(),lines=transcripts
        for t in tracks {
            guard var file=t.file else{continue}
            if checkBass,t.bassMap?.stereoReady != true,let bass=BassMap.read(file,in:root),t.bassMap==nil || bass.stereoReady {batch.bass[t.index]=bass}
            guard let duration=lengths[t.index],duration>0 else{continue}
            let base=file.lastPathComponent+".json"
            let lrc=file.deletingPathExtension().appendingPathExtension("lrc")
            let mix=folder.appendingPathComponent("words/"+base)
            let vocals=folder.appendingPathComponent("vocals/"+base)
            let table=root.appendingPathComponent("alignment/"+base)
            let original=LyricFile(file),lrcDate=LyricFile(lrc).date
            let mixDate=LyricFile(mix).date,vocalsDate=LyricFile(vocals).date
            let metadata=LyricFile(root.appendingPathComponent("stems-audio/"+base)).date
            let wav=LyricFile(root.appendingPathComponent("stems-audio/"+file.lastPathComponent+".wav")).date
            let aligned=LyricFile(table).date,offset=offsets[t.key] ?? 0
            let timing=LyricClock(offset,drifts[t.key] ?? 0)
            let hash=TrackAnalysis.hash(file.path),preference=preferences[t.key] ?? "Auto"
            let refined=root.appendingPathComponent("refined-lyrics/"+hash+".json")
            let reference=root.appendingPathComponent("synced-lyrics/"+hash+".json")
            let acoustic=root.appendingPathComponent("sung-words/"+hash+".json")
            let acousticFile=LyricFile(acoustic)
            let stamp="\(roman.stamp),\(acousticFile.date),\(acousticFile.size),\(LyricFile(refined).date),\(LyricFile(reference).date),\(preference),\(original.date),\(original.size),\(lrcDate),\(importedDate),\(vocalsDate),\(mixDate),\(metadata),\(wav),\(aligned),\(offset),\(duration)"
            let section=root.appendingPathComponent("stage-passages/"+hash+".json")
            let proof=LyricFile(section)
            let corrections=root.appendingPathComponent("roman-phrases/"+hash+".json")
            let notesFile=LyricFile(corrections)
            let lead=LyricFile(LeadCache.location(file,root))
            let revision=stamp+",\(timing.drift),\(lead.date),\(lead.size)"+",\(proof.date),\(proof.size),\(notesFile.date),\(notesFile.size)"
            guard stamps[t.index] != revision else{continue}

            file.removeAllCachedResourceValues()
            let stem=metadata>0 && wav>0 ? VocalStem.find(file,in:root):nil
            var display=[Word](),source="LRC"
            if lrcDate>0,let text=try? String(contentsOf:lrc,encoding:.utf8) {
                display=LyricSources.valid(LyricSources.lrc(text,duration:duration),duration:duration)
            }
            // Authored lyrics always bypass machine alignment. A stale or
            // invalid cache falls back to the same unaltered recognition.
            var alignment:WordAlignment?
            if display.isEmpty,aligned>0,let stem {
                alignment=WordAlignment.read(table,modified:original.date,size:original.size,
                    frames:stem.frames,stemModified:wav,
                    transcripts:["VDJ":importedDate,"VOCALS":vocalsDate,"MIX":mixDate])
            }
            func load(_ url:URL,_ modified:Double,_ name:String)->[Word] {
                guard original.date>0,modified>=original.date,let data=try? Data(contentsOf:url),
                      let raw=try? JSONDecoder().decode([Word].self,from:data) else{return []}
                let words=LyricSources.speech(raw,duration:duration)
                let kept=stem.map{words.filter($0.supports)} ?? words
                return alignment?.apply(name,raw:raw,keeping:kept) ?? kept
            }
            if display.isEmpty && importedDate>0 {
                if imported==nil {
                    imported=(try? JSONDecoder().decode([String:ImportedLyrics].self,from:Data(contentsOf:cache))) ?? [:]
                }
                if let item=imported?[file.path],abs(item.modified-original.date)<0.001 {
                    let kept=LyricSources.valid(item.words,duration:duration)
                    display=alignment?.apply("VDJ",raw:item.words,keeping:kept) ?? kept
                    source="VDJ"
                }
            }
            var usedAcoustics=false
            func retime(_ words:[Word],_ type:String)->[Word]? {
                guard acousticFile.size>0,stem != nil else{return nil}
                let result=SungWords.applied(acoustic,key:hash,original:original,stem:wav,source:type,
                                         reference:refined,duration:duration,words:words)
                usedAcoustics=result != nil
                return result
            }
            var mapped:[Caption]?
            if preference=="Speech" {display=[]}
            if (display.isEmpty || preference=="Aligned"),preference != "Speech",
               let fit=RefinedLyrics.accepted(file:refined,original:original,key:hash,reference:reference,
                   duration:duration,stem:metadata,vocals:vocalsDate,vdj:importedDate,mix:mixDate,alignment:aligned) {
                let rawClock=fit.unshifted
                let clock=retime(rawClock,"SYNC")
                let rows=timing.rows(fit.captions(offset:0,duration:duration,clock:clock ?? rawClock),duration:duration)
                mapped=rows;display=rows.flatMap(\.words);source="SYNC"
            }
            if display.isEmpty,mapped==nil {
                let voice=load(vocals,vocalsDate,"VOCALS"),raw=load(mix,mixDate,"MIX")
                let prefer=LyricSources.preferVocals(voice,over:raw)
                display=prefer ? LyricSources.fillGaps(voice,from:raw,duration:duration):raw
                source=prefer ? "VOCALS":"MIX"
                if let timed=retime(display,source) {display=timed}
            }
            // Always start from disk, even after a nudge or a cache refresh.
            if mapped==nil {display=timing.apply(display,duration:duration)}
            lines[t.index]=display.isEmpty ? nil:display
            let words=display.filter{$0.confidence>=0.75 && $0.end-$0.start>=0.06 && $0.token.count>=4 && !filler.contains($0.token)}
            let captions=mapped ?? Caption.group(display)
            // Convert once on the scan worker. Original words drive acoustic
            // alignment, phrase boundaries, speaker cues and Wordplay.
            let notes=RomanLyrics.corrections(corrections,size:notesFile.size)
            let reading=roman.display(display,using:notes)
            let changed=reading.count==display.count && zip(display,reading).contains{$0.word != $1.word}
            var romanLines:[Caption]?
            if changed {
                var at=0
                romanLines=captions.map { row in
                    let stop=at+row.words.count
                    defer {at=stop}
                    return Caption(words:Array(reading[at..<stop]))
                }
            }
            // Keep partial lyric timing off the DJ waveform, cue planner and
            // Wordplay search. File validation and romanization happen here.
            var passages:[Caption]?,romanPassages:[Caption]?
            if proof.size>0,stem != nil,preference != "Speech",mapped==nil,
               lrcDate==0,source != "VDJ",
               let sheet=RefinedLyrics.accepted(file:section,original:original,key:hash,reference:reference,
                   duration:duration,stem:metadata,vocals:vocalsDate,vdj:importedDate,mix:mixDate,
                   alignment:aligned,projectionStem:wav) {
                let rows=timing.rows(sheet.captions(offset:0,duration:duration),duration:duration)
                if !rows.isEmpty {
                    passages=rows
                    romanPassages=rows.map{Caption(words:roman.display($0.words,using:notes))}
                }
            }
            batch.changes.append(Update(index:t.index,stamp:revision,stem:stem,source:source,display:display,timeline:WordTimeline(display),
                                        captions:captions,words:words,indexByToken:Dictionary(grouping:words,by:\.token),
                                        romanWords:changed ? reading:nil,romanLines:romanLines,passages:passages,
                                        romanPassages:romanPassages,acoustic:usedAcoustics))
        }
        if !batch.changes.isEmpty {batch.wordplay=Wordplay(lines)}
        return batch
    }
}

extension Booth {
    private static var lyricJobs=[ObjectIdentifier:UUID]()

    private var lyricScan:LyricScan {
        LyricScan(tracks:library,lengths:lengths,offsets:lyricOffsets,stamps:stamps,transcripts:transcripts,root:dataRoot,preferences:lyricPreferences,drifts:lyricDrifts)
    }

    private func install(_ batch:LyricScan.Batch) {
        for (i,bass) in batch.bass where library[i].bassMap?.stereoReady != true {
            library[i].bassMap=bass
            for d in decks where d.track?.index==i {d.track.bassMap=bass}
        }
        for row in batch.changes {
            let i=row.index
            library[i].stem=row.stem
            for deck in decks where deck.track?.index==i {deck.track.stem=row.stem}
            let key=library[i].key
            appliedLyricClocks[i]=LyricClock(lyricOffsets[key] ?? 0,lyricDrifts[key] ?? 0)
            stamps[i]=row.stamp
            captions[i]=row.captions
            stagePassages[i]=row.passages
            romanPassages[i]=row.romanPassages
            romanCaptions[i]=row.romanLines
            romanWords[i]=row.romanWords
            transcripts[i]=row.display.isEmpty ? nil:row.display
            wordTimelines[i]=row.display.isEmpty ? nil:row.timeline
            lyricSources[i]=row.display.isEmpty ? nil:row.source
            if row.acoustic && !row.display.isEmpty {sungTracks.insert(i)}else{sungTracks.remove(i)}
            lyrics[i]=row.words.isEmpty ? nil:row.words
            wordIndex[i]=row.words.isEmpty ? nil:row.indexByToken
        }
        if let fresh=batch.wordplay {wordplay=fresh}
    }

    func refreshWords(){
        Self.lyricJobs[ObjectIdentifier(self)]=nil
        install(lyricScan.read(checkBass:false))
    }

    // Preparing a set can happen during an existing performance. Stat and
    // decode the optional analysis files away from the main and render queues.
    // A concurrent user change takes precedence over this read-only snapshot.
    func prepareSetMetadata(_ ticket:Int,then finish:@escaping ()->Void){
        let input=lyricScan
        DispatchQueue.global(qos:.userInitiated).async {
            let batch=autoreleasepool{input.read(checkBass:true)}
            DispatchQueue.main.async { [weak self] in
                guard let self,ticket==self.setTicket,self.preparingSet else{return}
                if self.stamps==input.stamps,self.lengths==input.lengths,
                   self.lyricOffsets==input.offsets,self.lyricDrifts==input.drifts,self.lyricPreferences==input.preferences,
                   self.library.count==input.tracks.count,
                   zip(self.library,input.tracks).allSatisfy({$0.index==$1.index && $0.file==$1.file}) {
                    self.install(batch)
                }
                finish()
            }
        }
    }

    // An interactive edit replaces the periodic read. Coalesce repeated
    // taps before starting disk work. Painting uses the pending offset now.
    func refreshWordsAsync(interactive:Bool=false,after:(()->Void)?=nil){
        let id=ObjectIdentifier(self)
        guard interactive || Self.lyricJobs[id]==nil else{return}
        let token=UUID()
        Self.lyricJobs[id]=token
        DispatchQueue.main.asyncAfter(deadline:.now()+(interactive ? 0.075:0)) { [weak self] in
            guard Booth.lyricJobs[id]==token else{return}
            guard let self else{Booth.lyricJobs[id]=nil;return}
            self.readWords(id,token,interactive,after)
        }
    }

    private func readWords(_ id:ObjectIdentifier,_ token:UUID,_ interactive:Bool,_ after:(()->Void)?){
        let input=lyricScan
        DispatchQueue.global(qos:interactive ? .userInitiated:.utility).async {
            let batch=autoreleasepool {input.read(checkBass:!interactive)}
            DispatchQueue.main.async { [weak self] in
                guard Booth.lyricJobs[id]==token else{return}
                Booth.lyricJobs[id]=nil
                guard let self,self.stamps==input.stamps,self.lengths==input.lengths,
                      self.lyricOffsets==input.offsets,self.lyricDrifts==input.drifts,self.lyricPreferences==input.preferences,self.library.count==input.tracks.count,
                      zip(self.library,input.tracks).allSatisfy({$0.index==$1.index && $0.file==$1.file}) else{return}
                self.install(batch)
                if interactive {self.lastHeard=nil;self.rank();self.needsDisplay=true}
                after?()
            }
        }
    }

    // Run only after a requested import or scan. An installation without the
    // optional stem environment can still use every original timing source.
    func alignImportedWords(_ paths:[String],completion:@escaping ()->Void) {
        let python=dataRoot.appendingPathComponent("stems/bin/python")
        let tool=dataRoot.deletingLastPathComponent().appendingPathComponent("Tools/align_words.py")
        guard speechJob==nil,!processingLibrary,!paths.isEmpty,FileManager.default.isExecutableFile(atPath:python.path),
              FileManager.default.isReadableFile(atPath:tool.path) else{completion();return}
        let task=Process()
        task.executableURL=python
        task.arguments=[tool.path,"--low-impact"]+paths
        task.qualityOfService = .utility
        task.standardOutput=FileHandle.nullDevice
        task.standardError=FileHandle.nullDevice
        task.terminationHandler={ [weak self] finished in
            DispatchQueue.main.async {
                guard let self,self.speechJob===finished else{return}
                self.speechJob=nil
                completion()
            }
        }
        do {try task.run();speechJob=task;message="Aligning word timing to local vocals…"}
        catch {completion()}
    }

    @objc func importDJLyrics(){
        guard speechJob==nil,!processingLibrary else{message="Lyric scan already running";return}
        let files=library.compactMap{$0.file?.path}
        guard !files.isEmpty else{message="Load local tracks to match";return}
        let process=Process()
        process.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
        let script=dataRoot.deletingLastPathComponent().appendingPathComponent("Tools/import_lyrics.py")
        process.arguments=[script.path]+files
        process.qualityOfService = .utility
        process.standardOutput=FileHandle.nullDevice
        process.standardError=FileHandle.nullDevice
        process.terminationHandler={ [weak self] task in
            DispatchQueue.main.async {
                guard let self else{return}
                self.speechJob=nil
                guard task.terminationStatus==0 else{self.message="Check VirtualDJ library access • see Tools/transcribe.md";return}
                self.alignImportedWords(files) {
                    self.refreshWords();self.rank()
                    let count=self.lyricSources.values.filter{$0=="VDJ"}.count
                    self.message="VirtualDJ timed lyrics on \(count) tracks"
                }
            }
        }
        do {try process.run();speechJob=process;message="Matching local VirtualDJ lyrics…"}
        catch {message="Could not start local lyric import"}
    }
}

extension Booth {
    func refreshStems(){
        for i in library.indices where library[i].bassMap?.stereoReady != true {
            guard let file=library[i].file,let bass=BassMap.read(file,in:dataRoot) else{continue}
            library[i].bassMap=bass
            for d in decks where d.track?.index==i {d.track.bassMap=bass}
        }
        for i in library.indices where library[i].stem==nil {
            guard let file=library[i].file,let stem=VocalStem.find(file,in:dataRoot) else{continue}
            library[i].stem=stem;stamps[i]=nil
            for d in decks where d.track.index==i {d.track.stem=stem}
        }
    }
}
