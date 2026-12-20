import AppKit

enum ProjectionMode: Int, CaseIterable {
    case directed, follow, led
    var title: String {
        switch self {
        case .directed: return "Music videos + LED breaks"
        case .follow: return "Music videos throughout"
        case .led: return "LED lyrics + lights"
        }
    }
    static var saved: Self {
        if CommandLine.arguments.contains("--check") { return .follow }
        return Self(rawValue: UserDefaults.standard.integer(forKey:"booth.projection")) ?? .directed
    }
}

enum FilmFinish:Int,CaseIterable {
    case clear = -1, dream = 0, haze = 1
    var title:String {
        switch self {
        case .clear:return "Clear"
        case .dream:return "Dream"
        case .haze:return "Soft edges"
        }
    }
    static var current:Self {
        let args=CommandLine.arguments
        if args.contains("--check") {
            if let i=args.firstIndex(of:"--film-focus"),args.indices.contains(i+1),
               let n=Int(args[i+1]),let value=Self(rawValue:n) {return value}
            return .dream
        }
        return Self(rawValue:UserDefaults.standard.integer(forKey:"booth.filmFinish")) ?? .dream
    }
}

enum WallProgram:Int,CaseIterable {
    case score,diodes,silk,fan,orbit,curtain,glass
    var name:String {
        switch self {
        case .score:return "Follow the music"
        case .diodes:return "LED matrix"
        case .silk:return "Silver thread"
        case .fan:return "Laser gantry"
        case .orbit:return "Eclipse"
        case .curtain:return "Light curtain"
        case .glass:return "Glass wall"
        }
    }
    static var current:Self {
        if CommandLine.arguments.contains("--check") {
            let args=CommandLine.arguments
            if let n=args.firstIndex(of:"--wall-program"),args.indices.contains(n+1),
               let raw=Int(args[n+1]),let program=Self(rawValue:raw) {return program}
            return .score
        }
        return Self(rawValue:UserDefaults.standard.integer(forKey:"booth.wallProgram")) ?? .score
    }
}

/// Plan both frames together so two newly opened screens never cover
/// each other. Each rectangle includes the title bar in windowed mode.
struct FilmAndWall {
    let film:R,wall:R
    init(desk:R,displays:[R]) {
        func small(_ bounds:R,_ right:Bool)->R {
            let w=min(floor((bounds.width-24)*0.5),floor((bounds.height-52)*16/9))
            let h=min(floor(w*9/16)+30,bounds.height-16)
            return R(x:right ? bounds.maxX-8-w:bounds.minX+8,y:bounds.maxY-8-h,width:w,height:h)
        }
        film=displays.first ?? small(desk,false)
        wall=displays.dropFirst().first ?? small(desk,true)
    }
}

extension Booth {
    func setProjectionMode(_ mode:ProjectionMode) {
        projectionMode=mode
        if !CommandLine.arguments.contains("--check") {
            UserDefaults.standard.set(mode.rawValue,forKey:"booth.projection")
        }
        stageScene=0
        if mode != .led {stageGroup = .musicVideo}
        projector?.resetProjection()
        message="Main screen • "+mode.title
        needsDisplay=true
    }

    @objc private func pickProjection(_ item:NSMenuItem) {
        guard let value=ProjectionMode(rawValue:item.tag) else{return}
        setProjectionMode(value)
        visuals()
    }

    /// Opening a second display never changes the main one, starts a deck
    /// or changes where the sound goes. A laptop can rehearse both windows.
    @objc func showLEDWindow() {
        if ledWindow==nil {
            let free=NSScreen.screens.first{ $0 != window?.screen && $0 != stage?.screen }
            let bounds=(free ?? window?.screen ?? NSScreen.main)?.visibleFrame ?? R(x:0,y:0,width:1280,height:800)
            let w=min(bounds.width*0.79,960),h=min(bounds.height*0.78,w*9/16)
            let rect=R(x:bounds.midX-w/2,y:bounds.midY-h/2,width:w,height:h)
            let output=NSWindow(contentRect:rect,styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
            output.title="Relay — LED Wall"
            output.collectionBehavior.insert(.fullScreenPrimary)
            output.isReleasedWhenClosed=false
            let view=Stage(frame:output.contentView!.bounds)
            view.autoresizingMask=[.width,.height]
            view.wantsLayer=true
            view.auxiliary=true
            view.booth=self
            view.led.warm()
            output.contentView!.addSubview(view)
            ledProjector=view
            ledWindow=output
        }
        ledWindow?.deminiaturize(nil)
        ledWindow?.orderFront(nil)
        ledProjector?.needsDisplay=true
    }

    @objc private func toggleLEDWindow() {
        if ledWindow?.isVisible==true && ledWindow?.isMiniaturized != true {
            ledWindow?.orderOut(nil)
        } else {showLEDWindow()}
    }

    @objc private func pairScreens() {
        guard stage?.styleMask.contains(.fullScreen) != true,
              ledWindow?.styleMask.contains(.fullScreen) != true else {
            message="Leave full screen before arranging both windows"
            needsDisplay=true
            return
        }
        guard let desk=window?.screen ?? NSScreen.main else{return}
        let others=NSScreen.screens.filter{$0 != desk}.map(\.visibleFrame)
        let pair=FilmAndWall(desk:desk.visibleFrame,displays:others)
        if projectionMode == .led || stageGroup != .musicVideo || stageScene != 0 {
            setProjectionMode(projectionMode == .led ? .directed:projectionMode)
        }
        // Keep a deliberately muted lyric layer muted. This action only
        // routes the screens and leaves the user's lighting choice intact.
        if !cleanFilm {toggleCleanFilm()}
        visuals()
        stage?.setFrame(pair.film,display:true)
        showLEDWindow()
        ledWindow?.setFrame(pair.wall,display:true)
        message=others.isEmpty ? "Film on the left • LED wall on the right":
            (others.count==1 ? "Film on display • LED wall on this Mac":"Film and LED wall on separate displays")
        needsDisplay=true
    }

    @objc private func toggleCleanFilm() {
        cleanFilm.toggle()
        if !CommandLine.arguments.contains("--check") {
            UserDefaults.standard.set(cleanFilm,forKey:"booth.cleanFilm")
        }
        projector?.resetProjection()
    }

    @objc private func moveScreen(_ item:NSMenuItem) {
        guard let screen=item.representedObject as? NSScreen,NSScreen.screens.contains(screen) else{return}
        if item.tag==1 {showLEDWindow()} else {visuals()}
        guard let win=item.tag==1 ? ledWindow:stage else{return}
        if win.styleMask.contains(.fullScreen) {
            message="Exit full screen before moving the window"
            return
        }
        win.setFrame(screen.visibleFrame,display:true)
    }

    @objc private func chooseFilmFinish(_ sender:NSMenuItem) {
        guard let value=FilmFinish(rawValue:sender.tag) else{return}
        setFilmFinish(value)
    }
    func setFilmFinish(_ value:FilmFinish) {
        filmFinish=value
        if !CommandLine.arguments.contains("--check") {
            UserDefaults.standard.set(value.rawValue,forKey:"booth.filmFinish")
        }
        message="Film focus • "+value.title
    }

    @objc private func chooseWall(_ sender:NSMenuItem) {
        guard let program=WallProgram(rawValue:sender.tag) else{return}
        setWallProgram(program)
    }
    func setWallProgram(_ program:WallProgram) {
        wallProgram=program
        if !CommandLine.arguments.contains("--check") {
            UserDefaults.standard.set(program.rawValue,forKey:"booth.wallProgram")
        }
        message="LED wall • "+program.name
        needsDisplay=true
    }

    func addProjectionMenu(_ menu:NSMenu) {
        let program=NSMenu()
        for mode in ProjectionMode.allCases {
            let item=program.addItem(withTitle:mode.title,action:#selector(pickProjection(_:)),keyEquivalent:"")
            item.target=self;item.tag=mode.rawValue
            item.state=stageScene==0 && projectionMode==mode && (mode == .led || VideoCue.supports(stageGroup)) ? .on:.off
        }
        program.addItem(.separator())
        let focus=NSMenu()
        for value in FilmFinish.allCases {
            let item=focus.addItem(withTitle:value.title,action:#selector(chooseFilmFinish(_:)),keyEquivalent:"")
            item.target=self;item.tag=value.rawValue;item.state=value==filmFinish ? .on:.off
        }
        program.addItem(withTitle:"Film focus    ·    "+filmFinish.title,action:nil,keyEquivalent:"").submenu=focus
        let looks=NSMenu()
        for option in WallProgram.allCases {
            let item=looks.addItem(withTitle:option.name,action:#selector(chooseWall(_:)),keyEquivalent:"")
            item.tag=option.rawValue;item.target=self;item.state=option==wallProgram ? .on:.off
        }
        program.addItem(withTitle:"Wall look    ·    "+wallProgram.name,action:nil,keyEquivalent:"").submenu=looks
        let pair=program.addItem(withTitle:"Arrange film + LED wall",action:#selector(pairScreens),keyEquivalent:"")
        pair.target=self
        pair.toolTip="Put the film and lights on separate displays. With one screen, show them side by side."
        let open=program.addItem(withTitle:"Separate LED window",action:#selector(toggleLEDWindow),keyEquivalent:"")
        open.target=self
        open.state=(ledWindow?.isVisible==true && ledWindow?.isMiniaturized != true) ? .on:.off
        open.toolTip="Keep the film on the main screen and send lyrics and lights to another."
        let clean=program.addItem(withTitle:"Keep main video clean with LED wall",action:#selector(toggleCleanFilm),keyEquivalent:"")
        clean.target=self
        clean.state=cleanFilm ? .on:.off
        clean.toolTip="While the LED window is open, leave lyrics and light breaks to that window. Close it to restore the main program."
        if NSScreen.screens.count>1 {
            for side in 0...1 {
                let displays=NSMenu()
                for (i,screen) in NSScreen.screens.enumerated() {
                    let option=displays.addItem(withTitle:"\(i+1)    "+screen.localizedName,action:#selector(moveScreen(_:)),keyEquivalent:"")
                    option.target=self;option.tag=side;option.representedObject=screen
                    option.state=(side==0 ? stage:ledWindow)?.screen==screen ? .on:.off
                }
                program.addItem(withTitle:side==0 ? "Move main output to":"Move LED wall to",action:nil,keyEquivalent:"").submenu=displays
            }
        }
        program.addItem(.separator())
        program.addItem(withTitle:"Video previews…",action:#selector(showRehearsals(_:)),keyEquivalent:"").target=self
        let mixes=program.addItem(withTitle:"Mix previews…",action:#selector(showRehearsals(_:)),keyEquivalent:"")
        mixes.target=self;mixes.tag=1
        let title = stageScene==0 && (projectionMode == .led || VideoCue.supports(stageGroup)) ? projectionMode.title:"Scene selection"
        menu.addItem(withTitle:"Outputs    ·    "+title,action:nil,keyEquivalent:"").submenu=program
        menu.addItem(.separator())
    }
}
