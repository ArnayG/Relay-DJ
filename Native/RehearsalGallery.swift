import AppKit
import AVFoundation

/// The private clip player has its own decoder. Nothing here loads a DJ deck,
/// touches the audio graph, changes a cue, or controls the projector.
final class RehearsalGallery: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private struct Clip: Decodable, Equatable {
        let fileKey,title,artist,file,source:String
        let kind:String?
        let start,length:Double
        let duration:Double?
        let edition:Int64?
        let letteredFrames:Int?
        var printed:Bool {kind=="Lyric video"}
        var hasLyrics:Bool {printed || (letteredFrames ?? 0)>0}
        var isMix:Bool {source=="MIX"}
        var location:URL {
            let dir=RehearsalGallery.folder
            return (isMix ? dir.deletingLastPathComponent():dir).appendingPathComponent(file)
        }
        var valid:Bool {
            if isMix {
                return fileKey==TrackAnalysis.hash("mix|"+file) && start==0 && (1...14400).contains(length) &&
                    file.range(of:"^[A-Za-z0-9][A-Za-z0-9_-]{0,119}\\.mp4$",options:.regularExpression) != nil &&
                    (try? location.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]))
                    .map{$0.isRegularFile==true && $0.isSymbolicLink==false}==true
            }
            return fileKey.count==64 && fileKey.allSatisfy(\.isHexDigit) && file.hasSuffix(".mp4") &&
            !file.contains("/") && file.utf8.count<256 && file.contains(String(fileKey.prefix(7))) &&
            start>=0 && (1...60).contains(length)
        }
    }
    private static let folder=dataRoot.deletingLastPathComponent().appendingPathComponent("Previews/Video Samples")
    private static let index=LibraryFilm.root.appendingPathComponent("gallery.json")
    private static let mixIndex=LibraryFilm.root.appendingPathComponent("mixes.json")
    private let window=NSWindow(contentRect:R(x:0,y:0,width:1040,height:506),
        styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
    private let search=NSSearchField()
    private enum Scope:Int {case all,video,lights,lyrics,mixes}
    private let scope=NSSegmentedControl(labels:["All","Videos","Lights","Lyrics","Mixes"],trackingMode:.selectOne,target:nil,action:nil)
    private var selection:Scope {Scope(rawValue:scope.selectedSegment) ?? .all}
    private let table=NSTableView()
    private let scroll=NSScrollView()
    private let screen=NSView()
    private let picture=AVPlayerLayer()
    private let player=AVPlayer()
    private let caption=NSTextField(labelWithString:"")
    private let info=NSTextField(labelWithString:"")
    private let count=NSTextField(labelWithString:"")
    private let newest=NSButton(checkboxWithTitle:"Newest first",target:nil,action:nil)
    private let advance=NSButton(checkboxWithTitle:"Play next",target:nil,action:nil)
    private let replay=NSButton()
    private let play=NSButton()
    private let position=NSSlider()
    private let timecode=NSTextField(labelWithString:"")
    private var nextTimeUpdate=0.0
    private let sound=NSButton()
    private let reveal=NSButton()
    private let make=NSButton()
    private var renderer:Process?
    private var cancelling=false
    private weak var booth:Booth?
    private var clips=[Clip](),mixes=[Clip](),shown=[Clip]()
    private var active:Clip?
    private var revision=0
    private var pending:String?
    private var nextRead=0.0
    private var reading=false
    private var indexDates=[Date?]()
    private var stoppedAudio:Bool {guard let b=booth else{return false};return !b.audioInUse && !b.listening && !b.isBusy && !b.hasLater && b.preview==nil && b.fullAuto==nil}
    var isOpen:Bool {window.isVisible}
    var playingKey:String? {active?.fileKey}
    var ready:Bool {picture.isReadyForDisplay && player.currentTime().seconds>0}
    var silent:Bool {player.isMuted}
    var clipCount:Int {shown.count}
    var mixCount:Int {mixes.count}
    var coverageTitle:String {window.title}
    var lyricCount:Int {clips.filter(\.hasLyrics).count}
    var onlyLyricClips:Bool {!shown.isEmpty && shown.allSatisfy(\.hasLyrics)}
    func selectLyrics() {
        scope.selectedSegment=Scope.lyrics.rawValue
        changeScope()
    }
    var newestSelected:Bool {
        guard newest.state == .on,let top=shown.first else{return false}
        return top==active && (top.edition ?? 0)==(shown.compactMap(\.edition).max() ?? 0)
    }
    func showLatest() {
        newest.state = .on
        changeScope()
    }
    // Exercise an actual end-of-item notification in the muted gallery test.
    func auditionNext(last:Bool=false)->String? {
        guard shown.count>1,advance.isEnabled else{return nil}
        let row=last ? shown.count-1:0
        table.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false)
        guard let current=active,current==shown[row] else{return nil}
        advance.state = .on
        position.doubleValue=max(0,current.length-0.48)
        scrub()
        player.play()
        return shown[last ? row:row+1].fileKey
    }
    var endedSequence:Bool {advance.state == .off && player.rate==0}
    var currentTime:Double {player.currentTime().seconds}
    var paused:Bool {player.rate==0}
    func pauseAndSeek(to seconds:Double) {
        if !paused {togglePlay()}
        position.doubleValue=seconds;scrub()
    }

    override init() {
        super.init()
        window.delegate=self;window.title="Relay   /   Video previews"
        window.appearance=NSAppearance(named:.darkAqua);window.backgroundColor=color(0x191a1c)
        window.contentMinSize=NSSize(width:790,height:410)
        window.isReleasedWhenClosed=false
        window.center()
        let body=window.contentView!
        for v in [search,scope,scroll,screen,caption,info,count,newest,advance,play,position,timecode,replay,sound,reveal,make] as [NSView] {body.addSubview(v)}
        search.placeholderString="Find a song or artist";search.delegate=self
        search.sendsSearchStringImmediately=true
        scope.target=self;scope.action=#selector(changeScope);scope.selectedSegment=0
        scope.controlSize = .small
        scope.setToolTip("Lyric videos and clips where Relay drew timed words",forSegment:Scope.lyrics.rawValue)
        scope.setToolTip("Dual outputs, transitions and recorded sets",forSegment:Scope.mixes.rawValue)
        table.addTableColumn(NSTableColumn(identifier:NSUserInterfaceItemIdentifier("clip")))
        table.headerView=nil;table.rowHeight=43;table.intercellSpacing=NSSize(width:0,height:1)
        table.focusRingType = .none;table.backgroundColor=color(0x111214);table.usesAlternatingRowBackgroundColors=true
        table.style = .plain;table.delegate=self;table.dataSource=self
        table.allowsMultipleSelection=false
        scroll.hasVerticalScroller=true;scroll.drawsBackground=true;scroll.backgroundColor=table.backgroundColor
        scroll.borderType = .noBorder;scroll.documentView=table
        screen.wantsLayer=true;screen.layer?.backgroundColor=NSColor.black.cgColor
        player.isMuted=true;player.actionAtItemEnd = .pause
        picture.videoGravity = .resizeAspect;picture.player=player
        screen.layer?.addSublayer(picture)
        caption.font = .systemFont(ofSize:17,weight:.semibold);caption.lineBreakMode = .byTruncatingTail
        info.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        info.textColor=muted;info.lineBreakMode = .byTruncatingTail
        count.font = .systemFont(ofSize:11,weight:.semibold);count.textColor=muted
        newest.controlSize = .small;newest.target=self;newest.action=#selector(changeScope)
        newest.toolTip="Start with the most recently rendered preview"
        advance.controlSize = .small
        advance.toolTip="Continue through this list once while the mixer is idle. Sound follows your choice."
        timecode.font = .monospacedDigitSystemFont(ofSize:11,weight:.medium)
        timecode.textColor=muted;timecode.alignment = .right
        position.target=self;position.action=#selector(scrub);position.isContinuous=true
        position.setAccessibilityLabel("Preview position")
        play.toolTip="Play or pause preview"
        play.target=self;play.action=#selector(togglePlay);play.isBordered=false
        play.image=NSImage(systemSymbolName:"play.fill",accessibilityDescription:"Play preview")
        play.alternateImage=NSImage(systemSymbolName:"pause.fill",accessibilityDescription:"Pause preview")
        play.setButtonType(.toggle)
        for (button,label,action) in [(replay,"Replay",#selector(restart)),(sound,"Sound off",#selector(toggleSound)),(reveal,"Show File",#selector(showFile)),(make,"New preview…",#selector(chooseRange))] {
            button.title=label;button.bezelStyle = .rounded;button.target=self;button.action=action
        }
        make.controlSize = .small;make.isEnabled=false
        windowDidResize(Notification(name:NSWindow.didResizeNotification))
    }
    func windowDidResize(_ note:Notification) {
        guard let body=window.contentView else{return}
        let w=body.bounds.width,h=body.bounds.height,l=min(332,max(286,w*0.30))
        search.frame=R(x:9,y:h-36,width:l-18,height:25)
        scope.frame=R(x:7,y:h-69,width:l-14,height:27)
        scroll.frame=R(x:0,y:28,width:l,height:h-104)
        table.tableColumns.first?.width=scroll.contentSize.width
        count.frame=R(x:12,y:6,width:l-132,height:16)
        newest.frame=R(x:l-108,y:4,width:104,height:20)
        screen.frame=R(x:l+1,y:99,width:w-l-1,height:h-99)
        play.frame=R(x:l+10,y:69,width:28,height:25)
        position.frame=R(x:l+44,y:69,width:w-l-165,height:24)
        timecode.frame=R(x:w-119,y:73,width:103,height:16)
        CATransaction.begin();CATransaction.setDisableActions(true);picture.frame=screen.bounds;CATransaction.commit()
        caption.frame=R(x:l+16,y:37,width:w-l-247,height:23)
        make.frame=R(x:w-222,y:34,width:116,height:27)
        advance.frame=R(x:w-101,y:39,width:90,height:19)
        info.frame=R(x:l+16,y:10,width:w-l-290,height:20)
        replay.frame=R(x:w-272,y:6,width:82,height:30)
        sound.frame=R(x:w-192,y:6,width:95,height:30)
        reveal.frame=R(x:w-98,y:6,width:90,height:30)
    }

    func show(_ owner:Booth,track:Track?=nil,mix:Bool=false) {
        booth=owner
        let wanted=track?.file.map{TrackAnalysis.hash($0.path)} ?? (active?.isMix==mix ? active?.fileKey:nil)
        search.stringValue="";scope.selectedSegment=(mix ? Scope.mixes:Scope.all).rawValue
        player.isMuted=true;advance.state = .off
        window.makeKeyAndOrderFront(nil);window.makeFirstResponder(search)
        count.stringValue="Reading previews…"
        pending=wanted
        readIndex(force:true)
    }
    // Sample exports are atomic. A fresh index can arrive during playback.
    // Never do file I/O on the transport tick or restart an unaffected clip.
    private func readIndex(force:Bool) {
        revision &+= 1
        let token=revision,previous=indexDates
        reading=true
        nextRead=ProcessInfo.processInfo.systemUptime+6
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let dates=[Self.index,Self.mixIndex].map{try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate}
            let changed=force || dates != previous
            let clips=changed ? decodeLocal([Clip].self,at:Self.index)?.filter{!$0.isMix && $0.valid}.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }:nil
            let reels=changed ? decodeLocal([Clip].self,at:Self.mixIndex)?.filter{$0.isMix && $0.valid}:nil
            DispatchQueue.main.async {
                guard let self,self.revision==token else{return}
                self.reading=false
                guard changed else{return}
                if let clips {self.clips=clips} else if dates[0]==nil {self.clips=[]}
                if let reels {self.mixes=reels} else if dates[1]==nil {self.mixes=[]}
                self.indexDates=dates
                self.updateCoverage()
                let collection=self.selection == .mixes ? self.mixes:self.clips
                let current=self.active?.fileKey
                let retained=collection.contains(where:{$0.fileKey==current}) ? current:nil
                self.filter(prefer:self.pending ?? retained)
            }
        }
    }
    private func updateCoverage() {
        let films=clips.filter{$0.source != "LED"}
        let grouped=Dictionary(grouping:films,by:{$0.kind ?? "Video"})
        let kinds=grouped.keys.sorted().map{"\($0)   \(grouped[$0]?.count ?? 0)"}.joined(separator:"\n")
        let coverage="\(films.count) with video   ·   \(clips.count-films.count) lights only"
        window.title="Relay   /   Video previews     ·     "+coverage
        let detail=kinds.isEmpty ? "No prepared video previews":kinds
        scope.setToolTip(detail,forSegment:Scope.video.rawValue)
        count.toolTip=coverage+"\n"+detail
        count.setAccessibilityHelp(coverage+"\n"+detail)
    }
    func windowWillClose(_ note:Notification) {
        revision &+= 1
        cancelRender()
        player.isMuted=true;stop()
        booth?.gallery=nil
    }
    func close(){window.close()}
    func windowDidMiniaturize(_ note:Notification){player.pause();player.isMuted=true;advance.state = .off}
    func numberOfRows(in tableView:NSTableView)->Int {shown.count}
    func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int)->NSView? {
        guard shown.indices.contains(row) else{return nil}
        let identifier=NSUserInterfaceItemIdentifier("rehearsal")
        let cell=tableView.makeView(withIdentifier:identifier,owner:nil) ?? NSView(frame:R(x:0,y:0,width:tableView.bounds.width,height:43))
        if cell.identifier==nil {
            cell.identifier=identifier
            for i in 0...1 {
                let line=NSTextField(labelWithString:"")
                line.font = .systemFont(ofSize:i==0 ? 13:11,weight:i==0 ? .medium:.regular)
                line.textColor=i==0 ? white:NSColor.secondaryLabelColor;line.lineBreakMode = .byTruncatingTail
                line.frame=R(x:12,y:i==0 ? 21:4,width:max(1,cell.bounds.width-24),height:16)
                line.autoresizingMask=[.width];cell.addSubview(line)
            }
        }
        let item=shown[row]
        (cell.subviews[0] as? NSTextField)?.stringValue=item.title
        (cell.subviews[1] as? NSTextField)?.stringValue=(item.source=="LED" ? "LED   /   ":"")+item.artist
        return cell
    }
    @objc private func changeScope(){pending=nil;advance.state = .off;filter(prefer:nil)}
    func controlTextDidChange(_ obj:Notification){pending=nil;filter(prefer:active?.fileKey)}
    func tableViewSelectionDidChange(_ note:Notification) {
        if shown.indices.contains(table.selectedRow) {select(shown[table.selectedRow])}
    }
    private func filter(prefer:String?) {
        let words=search.stringValue.split(whereSeparator:{$0.isWhitespace}).map{String($0)}
        let category=selection
        let mix=category == .mixes
        search.placeholderString=mix ? "Find a mix or transition":"Find a song, artist or video type"
        let collection=mix ? mixes:clips
        shown=collection.filter { c in
            if category == .video,c.source=="LED" {return false}
            if category == .lights,c.source != "LED" {return false}
            if category == .lyrics,!c.hasLyrics {return false}
            return words.allSatisfy{(c.title+" "+c.artist+" "+(c.kind ?? "")).localizedStandardContains($0)}
        }
        if newest.state == .on {shown.sort{($0.edition ?? 0)>($1.edition ?? 0)}}
        table.deselectAll(nil);table.reloadData()
        count.stringValue="\(shown.count) of \(collection.count) previews"
        guard !shown.isEmpty else {
            stop();caption.stringValue=collection.isEmpty ? (mix ? "No mix previews yet":"No local video previews"):"No matching previews"
            info.stringValue=collection.isEmpty ? "Prepared clips appear here":"Try another song or artist"
            return
        }
        let index=shown.firstIndex{$0.fileKey==prefer} ?? 0
        if prefer != nil && shown[index].fileKey != prefer && words.isEmpty {
            stop();caption.stringValue="Preview pending for this recording"
            info.stringValue="Select another song to preview"
            return
        }
        table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
        table.scrollRowToVisible(index)
    }
    private func stop() {
        if let item=player.currentItem {
            NotificationCenter.default.removeObserver(self,name:AVPlayerItem.didPlayToEndTimeNotification,object:item)
        }
        player.pause();player.replaceCurrentItem(with:nil);active=nil
        play.isEnabled=false;play.state = .off;position.isEnabled=false;position.doubleValue=0;timecode.stringValue=""
        sound.isEnabled=false;replay.isEnabled=false;reveal.isEnabled=false;advance.isEnabled=false
        if renderer==nil {make.isEnabled=false}
    }
    private func select(_ c:Clip) {
        pending=nil
        if active==c {return}
        stop()
        caption.stringValue=c.title+"   /   "+c.artist
        guard FileManager.default.fileExists(atPath:c.location.path) else{info.stringValue="File moved • refresh previews";return}
        active=c;replay.isEnabled=true;reveal.isEnabled=true
        let secs=Int(c.start.rounded())
        let words=c.hasLyrics && !c.printed ? "   /   Lyrics":""
        let kind=c.kind ?? (c.source=="LED" ? "LED":"Video")
        info.stringValue=kind+(c.isMix ? "":"   /   "+String(format:"%d:%02d",secs/60,secs%60)+words)
        info.toolTip=info.stringValue
        play.isEnabled=true;position.isEnabled=true;position.maxValue=c.length;nextTimeUpdate=0
        player.isMuted=true
        let item=AVPlayerItem(url:c.location)
        NotificationCenter.default.addObserver(self,selector:#selector(didFinish(_:)),
            name:AVPlayerItem.didPlayToEndTimeNotification,object:item)
        player.replaceCurrentItem(with:item);player.play()
        protectSound()
    }
    @objc private func didFinish(_ note:Notification) {
        guard let item=note.object as? AVPlayerItem else{return}
        // AVFoundation can post on a decoder thread. An intervening click
        // or a fresh export can already have replaced this item.
        DispatchQueue.main.async { [weak self,weak item] in
            guard let self,let item,item===player.currentItem,advance.state == .on,
                  !position.isHighlighted,window.isVisible,!window.isMiniaturized else{return}
            guard stoppedAudio,let current=active,let row=shown.firstIndex(of:current),
                  shown.indices.contains(row+1) else{
                advance.state = .off;player.isMuted=true;return
            }
            let listen = !player.isMuted
            table.selectRowIndexes(IndexSet(integer:row+1),byExtendingSelection:false)
            table.scrollRowToVisible(row+1)
            if listen,active==shown[row+1],stoppedAudio {player.isMuted=false}
            protectSound()
        }
    }
    /// Never send preview audio to a running performance.
    func protectSound() {
        if !reading && window.isVisible && ProcessInfo.processInfo.systemUptime>=nextRead {readIndex(force:false)}
        let available=active != nil && stoppedAudio
        if renderer != nil {
            if !stoppedAudio {cancelRender()}
        } else {
            let enabled=active?.isMix==false && booth?.canPrepareFilm==true
            if make.isEnabled != enabled {make.isEnabled=enabled}
            let help=enabled ? "Render a section or the full song without loading either deck" :
                active?.isMix==true ? "Select a song in All to make another preview":"Pause the decks and finish preparation first"
            if make.toolTip != help {make.toolTip=help}
        }
        if !available && !player.isMuted {player.isMuted=true}
        let canAdvance=available && shown.count>1
        if !canAdvance,advance.state != .off {advance.state = .off}
        if advance.isEnabled != canAdvance {advance.isEnabled=canAdvance}
        if sound.isEnabled != available {sound.isEnabled=available}
        let title=player.isMuted ? "Sound off":"Sound on"
        if sound.title != title {sound.title=title}
        let now=ProcessInfo.processInfo.systemUptime
        if let active,now>=nextTimeUpdate {
            nextTimeUpdate=now+0.09
            let t=player.currentTime().seconds
            if t.isFinite && !position.isHighlighted {
                position.doubleValue=t
                timecode.stringValue=Self.duration(t)+" / "+Self.duration(active.length)
            }
            play.state=player.rate==0 ? .off:.on
        }
    }
    private static func duration(_ seconds:Double)->String {
        let value=Int(max(0,seconds))
        return String(format:"%d:%02d",value/60,value%60)
    }
    @objc private func togglePlay() {
        guard let active else{return}
        if player.rate != 0 {player.pause()}
        else if player.currentTime().seconds>=active.length-0.10 {restart()}
        else {player.play()}
        nextTimeUpdate=0;protectSound()
    }
    @objc private func scrub() {
        guard let active else{return}
        let t=position.doubleValue
        timecode.stringValue=Self.duration(t)+" / "+Self.duration(active.length)
        let target=CMTime(seconds:t,preferredTimescale:600)
        let tolerance=CMTime(seconds:0.045,preferredTimescale:600)
        player.seek(to:target,toleranceBefore:tolerance,toleranceAfter:tolerance)
    }
    @objc private func restart(){player.seek(to:.zero);player.play()}
    @objc private func toggleSound(){
        guard stoppedAudio else{return}
        player.isMuted.toggle()
        protectSound()
        if !player.isMuted && player.rate==0 {restart()}
    }
    @objc private func showFile(){
        if let url=active?.location {NSWorkspace.shared.activateFileViewerSelecting([url])}
    }

    @objc private func chooseRange(){
        if renderer != nil {cancelRender();return}
        guard let active,!active.isMix,booth?.canPrepareFilm==true else{return}
        advance.state = .off;player.pause();player.isMuted=true;protectSound()
        let shots=PreviewShots.read(active.fileKey,source:active.source,edition:active.edition,duration:active.duration ?? 0)
        let form=PreviewRange(start:active.start,lightOnly:active.source=="LED",wall:booth?.wallProgram ?? .score,
            duration:active.duration ?? 0,breaks:FilmLibrary.shared.previewBreaks(fileKey:active.fileKey,source:active.source),
            shots:shots)
        let sheet=form.alert(title:active.title,printed:active.printed)
        sheet.beginSheetModal(for:window) { [weak self] response in
            guard response == .alertFirstButtonReturn,let self,self.active?.fileKey==active.fileKey else{return}
            guard let start=form.seconds else{
                self.info.stringValue="Enter a start like 1:05 or 65 seconds"
                return
            }
            self.export(active,mode:form.mode,start:start,length:form.length,ink:form.ink.state == .on,wall:form.wall)
        }
    }

    func cancelRender(){
        guard let renderer,renderer.isRunning,!cancelling else{return}
        cancelling=true;make.title="Stopping…";make.isEnabled=false
        renderer.terminate()
    }

    private func export(_ clip:Clip,mode:String,start:Double,length:Int,ink:Bool,wall:Int){
        guard let booth,booth.canPrepareFilm,renderer==nil else{
            info.stringValue="Pause the decks and finish preparation first";return
        }
        let root=dataRoot.deletingLastPathComponent(),fs=FileManager.default
        let python=dataRoot.appendingPathComponent("form/bin/python")
        let script=root.appendingPathComponent("Tools/films/audition.py")
        guard fs.isExecutableFile(atPath:python.path),fs.isReadableFile(atPath:script.path) else {
            info.stringValue="Install the local preview tools first";return
        }
        let job=Process(),pipe=Pipe()
        job.currentDirectoryURL=root;job.executableURL=python;job.qualityOfService = .utility
        job.environment=ProcessInfo.processInfo.environment.merging([
            "PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "OPENBLAS_NUM_THREADS":"1","VECLIB_MAXIMUM_THREADS":"1"
        ]){_,v in v}
        job.arguments=["-B","-u",script.path,"--app",Bundle.main.bundlePath,"--key",clip.fileKey,
                       "--mode",mode,"--start",String(start),"--seconds",String(length),
                       "--wall-program",String(wall)]+(ink ? []:["--no-ink"])
        job.standardOutput=pipe;job.standardError=pipe
        do {try job.run()} catch {info.stringValue="Could not start preview";return}
        renderer=job;booth.filmJob=job;cancelling=false
        make.title="Stop · 0%";make.isEnabled=true;make.toolTip="Stop making this preview"
        // Read progress on a utility queue. The gallery and the main mixer
        // never wait for a video frame, a child process or an encoder.
        DispatchQueue.global(qos:.utility).async { [weak self,weak booth] in
            let input=pipe.fileHandleForReading
            var tail="",outcome="Stopped Could not finish the preview"
            while true {
                let data=input.availableData
                if data.isEmpty {break}
                tail+=String(decoding:data,as:UTF8.self)
                while let end=tail.firstIndex(of:"\n"){
                    let line=String(tail[..<end]);tail.removeSubrange(...end)
                    if line.hasPrefix("Progress "),let percent=Int(line.dropFirst(9)){
                        DispatchQueue.main.async { [weak self] in
                            guard let self,self.renderer===job,!self.cancelling else{return}
                            self.make.title="Stop · \(percent)%"
                        }
                    } else if line.hasPrefix("Ready ") || line.hasPrefix("Stopped "){outcome=line}
                }
            }
            job.waitUntilExit()
            let result=outcome
            DispatchQueue.main.async { [weak self,weak booth] in
                if booth?.filmJob===job {booth?.filmJob=nil}
                guard let self,self.renderer===job else{return}
                self.renderer=nil;self.make.title="New preview…"
                let cancelled=self.cancelling
                self.cancelling=false;self.protectSound()
                guard self.window.isVisible else{return}
                if result.hasPrefix("Ready "),job.terminationStatus==0 {
                    guard self.active?.fileKey==clip.fileKey,self.stoppedAudio,!cancelled else{
                        booth?.message="Ready in Mix previews • "+clip.title;return
                    }
                    self.pending=TrackAnalysis.hash("mix|"+String(result.dropFirst(6)))
                    self.scope.selectedSegment=Scope.mixes.rawValue;self.search.stringValue=""
                    self.advance.state = .off;self.player.isMuted=true;self.readIndex(force:true)
                } else if self.active?.fileKey==clip.fileKey {
                    self.info.stringValue=cancelled ? "Preview stopped":String(result.dropFirst(8))
                    self.info.toolTip=self.info.stringValue
                }
            }
        }
    }
}

/// Select an album position without loading, seeking or arming a live deck.
private final class PreviewStrip:NSView {
    var duration=0.0, start=0.0, end=0.0
    var lights=[[Double]]()
    var pick:((Double)->Void)?
    var scrubbable=true
    override func draw(_ rect:NSRect) {
        guard duration>0 else{return}
        let w=bounds.width-4
        func x(_ time:Double)->Double { 2+w*clamp(time/duration) }
        let bar=R(x:2,y:5,width:w,height:12)
        NSColor(calibratedRed:0.86,green:0.55,blue:0.22,alpha:1).setFill()
        bar.fill()
        NSColor(calibratedRed:0.22,green:0.64,blue:0.88,alpha:1).setFill()
        for b in lights where b.count>=2 && b[0]<b[1] {
            R(x:x(b[0]),y:5,width:max(0,x(b[1])-x(b[0])),height:12).fill()
        }
        NSColor.black.withAlphaComponent(0.52).setFill()
        R(x:2,y:5,width:x(start)-2,height:12).fill()
        R(x:x(end),y:5,width:x(duration)-x(end),height:12).fill()
        NSColor.white.setFill()
        for edge in [start,end] {R(x:x(edge)-1,y:2,width:2,height:18).fill()}
    }
    override func mouseDown(with event:NSEvent) {
        guard scrubbable,duration>=2 else{return}
        let x=convert(event.locationInWindow,from:nil).x
        pick?(floor(min(duration-2,clamp((x-2)/max(1,bounds.width-4))*duration)))
    }
    override func mouseDragged(with event:NSEvent){mouseDown(with:event)}
}

final class PreviewRange:NSView,NSTextFieldDelegate {
    let start=NSTextField(),ink=NSButton(checkboxWithTitle:"Add Relay lyrics when available",target:nil,action:nil)
    private let output=NSPopUpButton(),size=NSPopUpButton(),lights=NSPopUpButton()
    private let from=NSTextField(labelWithString:"Start"),program=NSTextField(labelWithString:"Lights")
    private let modes:[String]
    private let strip=PreviewStrip(),summary=NSTextField(labelWithString:"")
    private var stills=[ShotButton]()
    private let breaks:[[Double]]
    var mode:String {modes[output.indexOfSelectedItem]}
    var wall:Int {lights.indexOfSelectedItem}
    var length:Int {[20,45,90,0][size.indexOfSelectedItem]}
    var seconds:Double? {length==0 ? 0:Self.parse(start.stringValue)}
    static func parse(_ value:String)->Double? {
        let parts=value.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:":",omittingEmptySubsequences:false)
        guard (1...2).contains(parts.count),let last=parts.last,let s=Double(last),s>=0,s.isFinite else{return nil}
        if parts.count==1{return s}
        guard let m=Int(parts[0]),m>=0,s<60 else{return nil}
        return Double(m)*60+s
    }
    init(start at:Double,lightOnly:Bool,wall:WallProgram,duration:Double=0,breaks:[[Double]]=[],shots:PreviewShots?=nil) {
        self.breaks=breaks
        modes=lightOnly ? ["led"]:["directed","film","dual","led"]
        let extra=duration>=2 && duration<=86400 ? 48.0:0.0
        let width:Double=shots==nil ? 304:438
        super.init(frame:R(x:0,y:0,width:width,height:145+extra+(shots==nil ? 0:151)))
        if let shots {
            let top=145+extra
            let heading=NSTextField(labelWithString:lightOnly ? "Choose a start   ·   Automatic lighting":"Choose a start   ·   Film frames")
            heading.frame=R(x:1,y:top+131,width:width-2,height:18)
            heading.font = .systemFont(ofSize:11,weight:.medium)
            heading.textColor = .secondaryLabelColor
            addSubview(heading)
            for (i,frame) in shots.frames.enumerated() {
                let r=R(x:Double(i%4)*110,y:top+(i<4 ? 65:2),width:108,height:61)
                guard let button=ShotButton(frame,rect:r) else{continue}
                button.target=self;button.action=#selector(startHere(_:))
                stills.append(button);addSubview(button)
            }
        }
        let labels=lightOnly ? ["LED wall"]:["Film with light breaks","Continuous film","Film and wall side by side","LED wall"]
        output.addItems(withTitles:labels)
        output.isEnabled = !lightOnly
        output.target=self;output.action=#selector(changed)
        lights.addItems(withTitles:WallProgram.allCases.map(\.name))
        lights.selectItem(at:wall.rawValue)
        lights.setAccessibilityLabel("Light program")
        size.addItems(withTitles:["20 seconds","45 seconds","90 seconds","Full song"])
        size.target=self;size.action=#selector(changed)
        let time=Int(at)
        start.stringValue=String(format:"%d:%02d",time/60,time%60)
        start.font = .monospacedDigitSystemFont(ofSize:13,weight:.regular)
        let title=NSTextField(labelWithString:"Output")
        output.setAccessibilityLabel("Output");size.setAccessibilityLabel("Length");start.setAccessibilityLabel("Start time")
        title.frame=R(x:0,y:119,width:54,height:18)
        output.frame=R(x:62,y:113,width:width-62,height:28)
        program.frame=R(x:0,y:84,width:54,height:18)
        lights.frame=R(x:62,y:78,width:width-62,height:28)
        from.frame=R(x:0,y:49,width:53,height:18)
        start.frame=R(x:65,y:45,width:72,height:24)
        size.frame=R(x:144,y:43,width:width-144,height:28)
        ink.frame=R(x:0,y:6,width:302,height:22);ink.state = .on
        ink.toolTip="Text printed in the music video always stays in the footage"
        for view in [title,output,program,lights,from,start,size,ink] as [NSView] {
            if view !== ink{view.frame.origin.y+=extra}
            addSubview(view)
        }
        if extra>0 {
            strip.duration=duration
            strip.frame=R(x:0,y:60,width:width,height:22)
            strip.toolTip="Click or drag to choose the starting point. Amber is the film program. Blue is the LED wall."
            summary.frame=R(x:1,y:38,width:width-2,height:17)
            summary.font = .monospacedDigitSystemFont(ofSize:11,weight:.medium)
            summary.textColor = .secondaryLabelColor
            addSubview(strip);addSubview(summary)
            strip.pick={ [weak self] time in
                guard let self else{return}
                self.start.stringValue=Self.clock(time);self.changed()
            }
            start.delegate=self
        }
        changed()
    }
    required init?(coder:NSCoder){nil}
    private static func clock(_ value:Double)->String {
        String(format:"%d:%02d",Int(value)/60,Int(value)%60)
    }
    func controlTextDidChange(_ note:Notification){changed()}
    func alert(title:String,printed:Bool)->NSAlert {
        let sheet=NSAlert()
        sheet.messageText=title
        sheet.informativeText="Save in Mix previews. Starting a deck or closing this window cancels the export." +
            (printed ? " Words in the original video remain visible.":"")
        sheet.accessoryView=self
        sheet.addButton(withTitle:"Make preview")
        sheet.addButton(withTitle:"Cancel")
        sheet.window.initialFirstResponder=start
        return sheet
    }
    @objc private func startHere(_ button:ShotButton) {
        if length==0 {size.selectItem(at:0)}
        start.stringValue=Self.clock(Double(button.time))
        changed()
    }
    @objc private func changed(){
        start.isEnabled=length>0;from.isEnabled=start.isEnabled
        lights.isEnabled=mode != "film";program.isEnabled=lights.isEnabled
        let total=strip.duration
        guard total>=2 else{return}
        strip.scrubbable=start.isEnabled
        strip.lights=mode=="directed" ? breaks:(mode=="led" ? [[0,total]]:[])
        let a=min(seconds ?? total,total)
        for still in stills {still.chosen=length>0 && Double(still.time)==a}
        let b=min(total,length==0 ? total:a+Double(length))
        strip.start=a;strip.end=b;strip.needsDisplay=true
        guard b-a>=2 else {
            summary.stringValue="Choose a start before "+Self.clock(total-2);return
        }
        let led=strip.lights.reduce(0.0) { sum,row in
            row.count<2 ? sum:sum+max(0,min(b,row[1])-max(a,row[0]))
        }
        let span=Self.clock(a)+" – "+Self.clock(b)
        let l=min(Int((b-a).rounded()),Int(led.rounded()))
        let f=Int((b-a).rounded())-l
        let material=mode=="dual" ? "Film + separate wall":(l==0 ? "Film":(f==0 ? "Lights":"\(f)s film · \(l)s lights"))
        summary.stringValue=span+"    "+material
        strip.setAccessibilityLabel(summary.stringValue)
    }
    func verifyShots(_ saved:PreviewShots)->Bool {
        guard stills.count==PreviewShots.count,stills.allSatisfy({bounds.contains($0.frame)}) else{return false}
        size.selectItem(at:3);changed()
        for (i,button) in stills.enumerated() {
            guard let action=button.action,NSApp.sendAction(action,to:button.target,from:button),
                  start.isEnabled,seconds==Double(saved.frames[i].time),strip.start==seconds,
                  length==20,button.chosen,stills.filter({$0.chosen}).count==1 else{return false}
        }
        return true
    }
    func verifyChoices()->Bool {
        guard !output.isEnabled || modes.count==4 else{return false}
        size.selectItem(at:3);changed()
        guard seconds==0,!start.isEnabled,length==0 else{return false}
        size.selectItem(at:1);changed()
        guard start.isEnabled,length==45 else{return false}
        if modes.count==1 {return mode=="led" && lights.isEnabled && !output.isEnabled}
        output.selectItem(at:1);changed()
        guard mode=="film",!lights.isEnabled else{return false}
        output.selectItem(at:2);changed()
        return mode=="dual" && lights.isEnabled
    }
    func verifyStrip()->Bool {
        guard summary.stringValue.contains("12s film · 8s lights") else{return false}
        strip.pick?(50)
        guard seconds==50,summary.stringValue.contains("20s lights")==false,
              summary.stringValue.contains("Lights") else{return false}
        size.selectItem(at:3);changed()
        guard !strip.scrubbable,strip.start==0,strip.end==120 else{return false}
        output.selectItem(at:1);changed()
        return strip.lights.isEmpty && summary.stringValue.hasSuffix("Film")
    }
}

extension Booth {
    @objc func showRehearsals(_ sender:NSMenuItem){
        let selection=(sender.representedObject as? String).flatMap{key in library.first{$0.key==key}}
        let window=gallery ?? RehearsalGallery()
        gallery=window
        window.show(self,track:selection,mix:sender.tag==1 && sender.representedObject==nil)
    }
}
