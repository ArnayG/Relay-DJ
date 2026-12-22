import AppKit
import AVFoundation
if CommandLine.arguments.dropFirst().first=="--check-planning" {exit(PlanningCheck.run())}
if CommandLine.arguments.dropFirst().first=="--inspect-pads" {
    let args=Array(CommandLine.arguments.dropFirst(2))
    guard args.count==4,let hit=Double(args[1]),hit.isFinite,hit>=0 else{
        print("Usage: Relay --inspect-pads <A edit start> <B desired entrance> <A file> <B file>")
        exit(2)
    }
    exit(PlanningCheck.inspect([args[0],args[2],args[3]],entrance:hit))
}
if CommandLine.arguments.dropFirst().first=="--inspect-picks" {
    exit(PlanningCheck.inspect(Array(CommandLine.arguments.dropFirst(2))))
}
// Offline library worker. Exit before creating an application or an audio graph.
if CommandLine.arguments.dropFirst().first=="--measure-leads" {
    exit(LeadCache.run(Array(CommandLine.arguments.dropFirst(2)),root:dataRoot) { url in
        try Track(title:"",genre:"",bpm:0,file:url,index:0).decodeSource()
    })
}
let app=NSApplication.shared
class AppDelegate:NSObject,NSApplicationDelegate {
    var window:NSWindow!
    func applicationDidBecomeActive(_ notification:Notification){
        guard let booth=window?.contentView as? Booth else{return}
        booth.records.discover(in:booth)
    }
    func applicationDidFinishLaunching(_ notification:Notification){
        if CommandLine.arguments.contains("--check") {
            setbuf(stdout,nil)
            print("Relay running muted tests •",ProcessInfo.processInfo.processIdentifier)
        }
        ProjectorFonts.register()
        if CommandLine.arguments.contains("--check") && CommandLine.arguments.contains("--wall") {
            do {
                try WallPreview.write(to:URL(fileURLWithPath:"Previews",isDirectory:true))
                exit(0)
            } catch {print("Projection preview failed",error);exit(1)}
        }
        FilmLibrary.shared.refresh(wait:CommandLine.arguments.contains("--check"))
        let booth=Booth()
        if CommandLine.arguments.contains("--check") {
            func shot(_ view:NSView,_ name:String){
                let image=NSImage(size:view.bounds.size)
                image.lockFocusFlipped(view.isFlipped)
                let origin=NSAffineTransform()
                origin.translateX(by:-view.bounds.minX,yBy:-view.bounds.minY);origin.concat()
                view.draw(view.bounds)
                if view === booth && !booth.search.isHidden {
                    NSGraphicsContext.saveGraphicsState()
                    let offset=NSAffineTransform();offset.translateX(by:booth.search.frame.minX,yBy:booth.search.frame.minY);offset.concat()
                    booth.search.draw(booth.search.bounds)
                    NSGraphicsContext.restoreGraphicsState()
                }
                image.unlockFocus()
                let rep=NSBitmapImageRep(data:image.tiffRepresentation!)!
                if name.hasPrefix("frame") {
                    try! rep.representation(using:.jpeg,properties:[.compressionFactor:0.9])!.write(to:dataRoot.appendingPathComponent(name+".jpg"))
                    return
                }
                try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"Previews/"+name+".png"))
            }
            if CommandLine.arguments.contains("--showcase") {
                for name in ProjectorFonts.names {precondition(NSFont(name:name,size:100)?.fontName==name)}
                try! booth.showcase(shot);exit(0)
            }
            if CommandLine.arguments.contains("--beat-fx") {
                BeatFXCheck.run()
                if !CommandLine.arguments.contains("--fx-audio") {exit(0)}
            }
            if CommandLine.arguments.contains("--audio-watch") {booth.checkAudioWatch();exit(0)}
            if CommandLine.arguments.contains("--cue-return") {
                do {try CueReturnCheck.run();exit(0)} catch {print("Cue return failure",error);exit(1)}
            }
            if CommandLine.arguments.contains("--hot-cue") {
                do {try StemRack.verifyHotCue();print("Audio-clock hot cue checks passed");exit(0)}
                catch {print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--grid-editor") {
                do {try GridEditorCheck.run();exit(0)}catch {print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--set-orders") {
                do {try booth.checkSetOrders();exit(0)}catch {print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--all-stems") {
                do {try booth.checkAllStems();exit(0)}catch {print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--prepare-library") {
                do {try booth.auditLibrary();exit(0)}catch {print(error);exit(1)}
            }
            if CommandLine.arguments.contains("--printed-entry") {try! booth.checkPrintedEntry();exit(0)}
            if CommandLine.arguments.contains("--assist-guard") {try! booth.checkAssistGuard();exit(0)}
            booth.prepareMusic()
            let timeout=Date().addingTimeInterval(18)
            while !booth.loading.isEmpty && Date()<timeout {RunLoop.current.run(until:Date().addingTimeInterval(0.03))}
            print("Library",booth.library.count)
            for d in booth.decks {
                print(d.track.title,d.duration,d.track.bpm,d.grid,d.cue)
                d.seek(d.cue+32*d.beat,play:false)
            }
            if CommandLine.arguments.contains("--film-stamps") {
                booth.printFilmStamps();exit(0)
            }
            if CommandLine.arguments.contains("--film-passages") {
                do {try booth.checkFilmPassages();exit(0)}
                catch {print("Projector passage check",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--film-clock") {
                do {try booth.checkFilmClock();exit(0)}
                catch {print("Clock check",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--film-gallery") {
                do {try booth.checkRehearsals();exit(0)}
                catch {print("Gallery check",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--film-shots") {
                do {try booth.checkPreviewShots();exit(0)}
                catch {print("Preview frames",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--film-clips") {
                do {try booth.checkFilmClips();exit(0)}
                catch {print("Clip check",error.localizedDescription);exit(1)}
            }
            booth.rank()
            precondition(booth.picks.filter{$0.style==9}.count<=1)
            booth.checkWordplay()
            if CommandLine.arguments.contains("--alternate-entries") {
                do {try booth.checkAlternateEntries(shot);exit(0)}catch {print("Alternate entries",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--film-lights") {
                do {try booth.checkFilmLights();exit(0)}
                catch {print("Film light check",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--film-inventory") || CommandLine.arguments.contains("--film-batch") {
                do {
                    if CommandLine.arguments.contains("--film-batch") {try booth.checkFilmBatch()}
                    else {try booth.checkFilmInventory()}
                    exit(0)
                }catch{print("Film check",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--lyric-reel") {
                do {try booth.checkLyricReel();exit(0)}
                catch {print("Lyric rehearsal",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--phrase-check") {
                do {try booth.checkPhrasing(shot);exit(0)}catch {print("Phrase test",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--trials") {
                do {try booth.checkTrials(shot);exit(0)}catch {print("Trials",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--fx-audio") {
                do {try booth.checkFXAudio(shot);exit(0)}catch{print("FX test",error);exit(1)}
            }
            if CommandLine.arguments.contains("--lyric-slide") {booth.checkLyricSlide(shot);exit(0)}
            if CommandLine.arguments.contains("--wordplay") {try! booth.auditWordplay();exit(0)}
            for (id,lines) in booth.captions {
                precondition(lines.flatMap{$0.words}.count==(booth.transcripts[id]?.count ?? 0))
            }
            print("Scanned",booth.lyrics.count,"suggestions",booth.picks.count)
            let answer=DeskPlan(fader:[0.2,0.4,0.75],bassSwap:0.4,midCut:0.7,echo:0.8)
            precondition(answer.position(0)==0 && answer.position(1)==1)
            if CommandLine.arguments.contains("--attach-stems") {
                do {try booth.auditAttachments(shot);exit(0)}catch{print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--stem-blends") {
                do {try booth.auditStemMoves(shot);exit(0)}catch{print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--mix-lab") {
                do {try booth.exerciseMoves(shot);exit(0)}catch {print("Mix test",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--routines") {
                do {try booth.auditRoutines();exit(0)}catch{print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--tempo-bridge") {
                do {try booth.auditTempoBridge();exit(0)}catch{print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--request-edit") {
                do {try booth.auditRequestEdit();exit(0)}catch{print("Request edit",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--set-pins") {
                do {try booth.checkPins(shot);exit(0)}catch {print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--program") {
                do {try booth.exerciseProgram(shot);exit(0)}catch {print("Program failure",error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--screens") {booth.checkScreens(shot);exit(0)}
            if CommandLine.arguments.contains("--controller") {
                do {try booth.checkController();exit(0)}catch{print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--full-auto") {
                do {try booth.checkFullAuto(shot);exit(0)}catch{print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--browser") {
                do {try booth.auditBrowser(shot);exit(0)}catch{print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--recommendations") {
                do {try booth.auditRecommendations(shot);exit(0)}catch{print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--pitch-pads") {
                do {try booth.auditPitch(shot);exit(0)}catch{print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--layers") {
                do {try booth.auditLayers(shot);exit(0)}catch{print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--flow") {
                do {try booth.auditFlow(shot);exit(0)}catch {print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--bass-plan") {
                do {try booth.auditBassPlans();exit(0)}catch {print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--bass") {
                do {try booth.checkBass(shot);exit(0)}catch {print(error.localizedDescription);exit(1)}
            }
            if CommandLine.arguments.contains("--pairs"){try! booth.checkPairs();exit(0)}
            if CommandLine.arguments.contains("--set") {
                booth.engine.mainMixerNode.outputVolume=0
                let hour=CommandLine.arguments.contains("--hour")
                booth.setMinutes=hour ? 60:30
                booth.setGenres=["Dance","Hip-Hop","House"]
                if CommandLine.arguments.contains("--video-only") {
                    FilmLibrary.shared.refresh(wait:true)
                    let all=booth.eligibleTracks
                    booth.setVideoOnly=true
                    precondition(booth.eligibleTracks.count>=all.filter{FilmLibrary.shared.contains($0)}.count)
                    precondition(booth.eligibleTracks.allSatisfy{FilmLibrary.shared.contains($0)})
                }
                booth.showSet=true;booth.buildSet(selection:booth.testSelection)
                func pump(_ seconds:Double,while condition:()->Bool){
                    let until=booth.clock+seconds
                    while condition() && booth.clock<until {RunLoop.current.run(until:Date().addingTimeInterval(0.025));booth.tick()}
                }
                pump(120){booth.preparingSet}
                print(booth.setStatus)
                precondition(!booth.setRows.isEmpty)
                precondition(Set(booth.setRows.map{$0.track.index}).count==booth.setRows.count)
                precondition(booth.setRows.allSatisfy{!booth.setGenres.isDisjoint(with:$0.track.crates)})
                precondition(booth.setRows.dropLast().allSatisfy{$0.clip != nil})
                for (j,row) in booth.setRows.enumerated() where row.style==9 {
                    precondition(!booth.setRows[..<j].suffix(7).contains{$0.style==9})
                }
                precondition(abs(booth.setRows.last!.end-Double(booth.setMinutes*60))<0.1)
                if booth.setVideoOnly {
                    precondition(booth.setRows.allSatisfy{FilmLibrary.shared.contains($0.track)})
                    print("Video set",booth.setMinutes,"min",booth.setRows.count,"unique tracks with footage")
                }
                shot(booth,hour ? "Hour":"Setlist")
                booth.playSet()
                pump(15){!booth.setDeckReady}
                precondition(booth.setDeckReady && booth.decks[0].running)
                let first=booth.setRows[0]
                let overlap=Double((first.blendBars ?? editBars(first.style))*4)*booth.decks[0].beat/first.tempo
                booth.decks[0].seek(first.cue+first.sourceSpan-overlap*first.tempo-1,play:true)
                pump(25){booth.setIndex==0}
                precondition(booth.setIndex==1 && booth.decks[1].running)
                pump(10){!booth.setDeckReady}
                shot(booth,hour ? "HourPlaying":"SetPlaying")
                booth.nextSet()
                pump(8){booth.setIndex==1}
                precondition(booth.setIndex==2)
                booth.takeOver();precondition(!booth.performingSet && booth.decks[0].running)
                booth.decks[0].seek(0,play:false)
                booth.setRows=Array(booth.setRows.prefix(1));booth.setRows[0].span=1.0
                booth.playSet()
                pump(10){booth.performingSet}
                precondition(!booth.decks[0].running && !booth.performingSet)
                print("Setlist ready, timed handoff, Next, take over and closing fade passed")
                exit(0)
            }
            if CommandLine.arguments.contains("--fx") {
                booth.engine.mainMixerNode.outputVolume=0;booth.toggle(0)
                let stage=Stage(frame:R(x:0,y:0,width:960,height:540))
                stage.booth=booth
                for (index,kind) in [3,5,7,15].enumerated() {
                    let start=booth.clock
                    for j in 0...47 {
                        let f=Double(j)/47
                        let wait=start+Double(j)/16-booth.clock
                        if wait>0 {RunLoop.current.run(until:Date().addingTimeInterval(wait))}
                        stage.previewMix=(kind,f)
                        autoreleasepool {shot(stage,String(format:"frameFX%03d",index*48+j))}
                    }
                }
                exit(0)
            }
            shot(booth,"Console")
            booth.checkControls()
            if CommandLine.arguments.contains("--controls") {exit(0)}
            booth.expand();shot(booth,"Browser");booth.expand()
            booth.search.stringValue="Rihanna"
            if booth.library.contains(where:{$0.genre=="Rihanna"}) {precondition(!booth.visibleTracks.isEmpty)}
            booth.search.stringValue=""
            for t in booth.library.prefix(4) {
                let (estimated,_)=beatGrid(try! t.decode())
                print(t.title,t.bpm,estimated)
            }
            booth.engine.mainMixerNode.outputVolume=0
            precondition(abs(beatCorrection(0.99,0.01)-0.02)<0.000001)
            precondition(abs(beatCorrection(0.01,0.99)+0.02)<0.000001)
            booth.cueDown(0)
            booth.cueDown(0)
            precondition(booth.decks[0].running)
            booth.cueUp()
            precondition(!booth.decks[0].running && abs(booth.decks[0].position-booth.decks[0].cue)<0.001)
            booth.toggle(0)
            precondition(booth.decks[0].running)
            booth.choose(0);booth.launch();precondition(booth.auto != nil)
            booth.setAssist();precondition(booth.auto==nil)
            shot(booth,"Manual")
            booth.launch();precondition(booth.auto==nil)
            booth.setAssist();booth.style=2;booth.launch()
            RunLoop.current.run(until:Date().addingTimeInterval(0.9))
            booth.tick()
            precondition(booth.cross==1 && booth.decks[1].running && !booth.decks[0].running)
            booth.decks[1].loop();booth.decks[1].loop()
            booth.choose(0);booth.launch()
            let until=Date().addingTimeInterval(7)
            var captured=false
            while booth.auto != nil && Date()<until {
                RunLoop.current.run(until:Date().addingTimeInterval(0.025))
                booth.tick()
                if !captured && booth.cross<0.55 {
                    captured=true
                    let stage=Stage(frame:R(x:0,y:0,width:1280,height:720))
                    stage.booth=booth
                    shot(stage,"Stage")
                    shot(booth,"Mix")
                }
            }
            precondition(captured && booth.cross==0 && booth.decks[0].running && !booth.decks[1].running)
            if booth.decks.allSatisfy({$0.track.bpm>0}) {
                let a=booth.decks[0],b=booth.decks[1]
                precondition(abs(a.track.bpm*Double(a.speed.rate)-b.track.bpm*Double(b.speed.rate))<0.001)
            }
            // Encoding the Retina gallery can exceed the blend duration.
            // Capture the scene gallery outside the transport timing assertion.
            do {
                let stage=Stage(frame:R(x:0,y:0,width:1280,height:720))
                stage.booth=booth
                for i in 1..<booth.sceneList.count {
                    booth.stageScene=i
                    stage.previewWord=i==4 ? "AFTERGLOW":nil
                    booth.stageWords=i==4
                    autoreleasepool {shot(stage,"Scene"+String(i))}
                }
                booth.stageWords=false;booth.stageScene=0
            }
            for kind in 10...15 {
                booth.choose(kind)
                booth.launch()
                guard let plan=booth.auto else{fatalError("Missing desk plan")}
                booth.auto=(booth.clock-plan.len*0.52,plan.len,plan.from,plan.to,kind)
                booth.tick()
                precondition(booth.cross>0 && booth.cross<1)
                if kind==10 {
                    shot(booth,"LiveDesk")
                    booth.generated=nil;booth.runDesk(0.52,kind:10,to:1,from:0)
                    let base=booth.cross
                    booth.generated=answer
                    booth.runDesk(0.52,kind:10,to:1,from:0)
                    precondition(abs(booth.cross-base)>0.001)
                    precondition(booth.decks[0].echo.wetDryMix>0)
                    booth.generated=nil
                }
                booth.cancel()
                precondition(booth.strips.isEmpty && booth.decks.allSatisfy{$0.knobs.allSatisfy{$0==0}})
                booth.decks[1].seek(booth.decks[1].cue,play:false)
                booth.cross=0;booth.levels()
            }
            if CommandLine.arguments.contains("--vj") {
                let stage=Stage(frame:R(x:0,y:0,width:960,height:540))
                stage.booth=booth
                let start=booth.clock
                for n in 0..<192 {
                    let when=start+Double(n)/16
                    while booth.clock<when {
                        RunLoop.current.run(until:Date().addingTimeInterval(min(0.015,when-booth.clock)))
                        booth.tick()
                    }
                    booth.stageScene=[2,3,1,4][n/48]
                    booth.stageWords=n>=144
                    autoreleasepool {shot(stage,String(format:"frameVJ%03d",n))}
                }
                exit(0)
            }
            if CommandLine.arguments.contains("--movie") {
                booth.choose(10);booth.launch()
                let start=booth.auto!.at,len=booth.auto!.len
                for j in 0...64 {
                    let when=start+len*Double(j)/64
                    while booth.clock<when {
                        RunLoop.current.run(until:Date().addingTimeInterval(min(0.02,when-booth.clock)))
                        booth.tick()
                    }
                    autoreleasepool {shot(booth,String(format:"frame%03d",j))}
                }
                exit(0)
            }
            booth.choose(7)
            booth.launch()
            let cutoff=Date().addingTimeInterval(14)
            var started=false
            while booth.isBusy && Date()<cutoff {
                RunLoop.current.run(until:Date().addingTimeInterval(0.025));booth.tick()
                if booth.decks[1].edit != nil {started=true}
            }
            print("Scheduled brake",started,booth.cross,booth.message)
            precondition(started && booth.cross==1 && booth.decks[1].running && booth.decks[1].edit==nil)
            booth.decks[1].seek(booth.decks[1].cue,play:false)
            booth.cross=0;booth.levels();booth.rank()
            if let words=booth.transcripts[booth.decks[0].track.index],!words.isEmpty {
                let d=booth.decks[0],stage=Stage(frame:R(x:0,y:0,width:1280,height:720))
                let line=booth.captions[d.track.index]?.first(where:{$0.words.count>=5 && $0.start>60})
                let start=line?.words[2].start ?? words[words.count/2].start
                d.seek(start,play:true);booth.stageScene=5;booth.stageWords=true;stage.booth=booth
                RunLoop.current.run(until:Date().addingTimeInterval(0.13))
                shot(stage,"LyricLine")
            }
            print("Passed phase wrap, cue preview, tempo sync, manual override, transition, loop and rendering")
            exit(0)
        }
        window=NSWindow(contentRect:booth.frame,styleMask:[.titled,.miniaturizable,.resizable,.closable],backing:.buffered,defer:false)
        // AppDelegate still needs the content view to finish a recording
        // after the last window closes.
        window.isReleasedWhenClosed=false
        let controller=NSMenuItem(title:"iPad Controller",action:#selector(Booth.toggleController(_:)),keyEquivalent:"i")
        controller.target=booth;menu.insertItem(controller,at:0)
        let guests=NSMenuItem(title:"Song Requests…",action:#selector(Booth.showRequests),keyEquivalent:"r")
        guests.target=booth;menu.insertItem(guests,at:1)
        bar.addItem(booth.performanceMenu())
        window.title="Relay   •   Performance"
        window.appearance=NSAppearance(named:.darkAqua)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentMinSize=NSSize(width:980,height:630)
        window.contentView=booth
        if let s=window.screen ?? NSScreen.main {
            let visible=window.contentRect(forFrameRect:s.visibleFrame.insetBy(dx:10,dy:8))
            window.setContentSize(NSSize(width:min(1792,visible.width),height:min(1080,visible.height)))
        }
        window.setFrameAutosaveName("RelayPerformanceFlexible")
        window.center();window.makeKeyAndOrderFront(nil);window.makeFirstResponder(booth)
        app.activate(ignoringOtherApps:true)
        if CommandLine.arguments.contains("--check-close") {
            DispatchQueue.main.async {self.window.performClose(nil)}
            return
        }
        booth.start()
    }
    func applicationDidResignActive(_ notification:Notification){(window?.contentView as? Booth)?.releaseJog()}
    func applicationWillTerminate(_ notification:Notification){
        let booth=window?.contentView as? Booth
        booth?.gallery?.cancelRender()
        booth?.recorder.stop()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{true}
}
let delegate=AppDelegate()
app.delegate=delegate
app.setActivationPolicy(CommandLine.arguments.contains("--check") ? .accessory:.regular)
let bar=NSMenu(),item=NSMenuItem(),menu=NSMenu()
bar.addItem(item);item.submenu=menu
menu.addItem(withTitle:"Quit Relay",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
app.mainMenu=bar
app.run()
