import SwiftUI
import AppKit

private let checksOnly = CommandLine.arguments.contains("--checks-only")
private let manualOnly = CommandLine.arguments.contains("--manual-preview")
private let timingOnly = CommandLine.arguments.contains("--timing-preview")

private func verifyGeometry(_ panel: Panel) {
    precondition(Set(panel.parts.map(\.id)).count == panel.parts.count)
    for p in panel.parts {
        precondition(CGRect(origin:.zero,size:Panel.size).contains(p.bounds))
        let center = CGPoint(x:p.bounds.midX,y:p.bounds.midY)
        precondition(p.contains(center) == p.enabled,"Hit test \(p.id)")
        // Mini, 4:3, 11-inch and 13-inch landscape windows. Simulate
        // touch positions in screen points and undo the centered margins.
        for (w,h) in [(1133,744),(1024,768),(1194,834),(1376,1032)] {
            let screen=CGSize(width:w,height:h), fit=Panel.fittedSize(in:screen)
            precondition(fit.width <= screen.width+0.001 && fit.height <= screen.height+0.001)
            precondition(abs(fit.width/fit.height-1.5) < 1e-6)
            let scale = fit.width/Panel.size.width
            let left=(screen.width-fit.width)/2, top=(screen.height-fit.height)/2
            let x=left+center.x*scale, y=top+center.y*scale
            let logical=Panel.localPoint(CGPoint(x:x-left,y:y-top),in:fit)
            let hit=panel.parts.first { $0.contains(logical) }
            precondition(hit?.id == (p.enabled ? p.id : nil),"Scaled hit \(p.id) at \(w)×\(h)")
            if ["quantize","pfl","phonesLevel","phonesMix","tempoStep","fxNext","fxTime","echo"].contains(p.action)
                || ["openVisuals","returnDJ","sceneBank","visualPage","openPicks","closePicks","pickArm","pickPage","pickLoad","pickTrial","pickHalf"].contains(p.action) || p.action.hasPrefix("vj")
                || (panel.state.decks[p.deck].beatFX != nil && ["vinyl","echoToggle"].contains(p.action)) {
                precondition(min(p.bounds.width,p.bounds.height)*scale >= 44)
            }
        }
        for other in panel.parts where other.id != p.id {
            precondition(!p.bounds.intersects(other.bounds),"Overlap \(p.id) \(other.id)")
        }
        precondition(p.limits.contains(p.resetValue))
        guard [.vertical, .horizontal, .dial].contains(p.kind) else { continue }
        let x = p.kind == .horizontal ? p.travel : 0
        let y = p.kind == .horizontal ? 0 : p.travel * (p.action == "tempo" ? 1 : -1)
        let full = p.dragged(from:.zero,to:CGPoint(x:x,y:y))
        let minimum = p.dragged(from:.zero,to:CGPoint(x:-x,y:-y))
        precondition(full == p.limits.upperBound && minimum == p.limits.lowerBound)
    }
}

private func demoVisuals(_ scene:Int=0)->PadVisuals {
    #if PAD_WALL_CATALOG
    let names=WallScenes.names, order=WallScenes.manualOrder, group=SceneGroup.wall.name
    #else
    // Deliberately nonsequential IDs and a partial last bank exercise a Mac
    // whose catalog differs from the current build.
    let names=(0..<13).map{"Sample \($0)"},order=[0,8,9,10,11,12,1,2,3,4,5,6,7],group="Demo"
    #endif
    return PadVisuals(screen:true,scene:scene,names:names,order:order,
                      group:group,words:true,recognition:false,motion:"Marquee",roman:true,projection:0,ledScreen:false,focus:0,wall:0,curtain:true,glass:false)
}

private func verifyVisuals(_ sample:PadState) throws {
    let encoder=JSONEncoder(),decoder=JSONDecoder()
    var state=sample
    let v=demoVisuals(),count=(v.names.count+Panel.sceneKeys-1)/Panel.sceneKeys
    func changed(_ name:String,_ value:Double,_ deck:Int=0)->PadVisuals.Change? {
        v.change(PadCommand(action:name,deck:deck,value:value))
    }
    precondition(changed("vjScreen",0) == .screen(false) && changed("vjScreen",1) == .screen(true))
    precondition(changed("vjLED",0) == .ledScreen(false) && changed("vjLED",1) == .ledScreen(true))
    precondition(changed("vjLED",2)==nil && changed("vjLED",0,1)==nil)
    for i in 0...2 {precondition(changed("vjProjection",Double(i)) == .projection(i))}
    for n in [-1.0,0.5,3,.greatestFiniteMagnitude,.infinity,.nan] {precondition(changed("vjProjection",n)==nil)}
    precondition(changed("vjProjection",0,1)==nil)
    for i in -1...1 {precondition(changed("vjFocus",Double(i)) == .focus(i))}
    for i in 0...6 {precondition(changed("vjWall",Double(i)) == .wall(i))}
    for value in [-2.0,0.5,7,.infinity,.nan] {
        precondition(changed("vjFocus",value)==nil && changed("vjWall",value)==nil)
    }
    precondition(changed("vjFocus",2)==nil && changed("vjWall",-1)==nil && changed("vjWall",3,1)==nil)
    var older=v
    older.glass=true
    precondition(older.selectedWall==6 && older.wall==0)
    older.glass=nil
    precondition(older.lastWall==5 && older.selectedWall==0)
    older.curtain=nil
    precondition(older.lastWall==4)
    older.focus=nil;older.wall=nil
    state.visuals=older
    let oldLooks=Panel(state,page:.looks)
    precondition(oldLooks.page == .outputs && !oldLooks.parts.contains{$0.action=="openLooks"})
    verifyGeometry(oldLooks)
    precondition(changed("vjWords",0) == .words(false) && changed("vjMotion",0) == .motion)
    precondition(changed("vjRoman",0) == .roman(false) && changed("vjRoman",1) == .roman(true))
    precondition(changed("vjRoman",2)==nil && changed("vjRoman",0,1)==nil)
    var legacyVJ=v
    legacyVJ.roman=nil;legacyVJ.projection=nil;legacyVJ.ledScreen=nil
    precondition(legacyVJ.change(PadCommand(action:"vjRoman",deck:0,value:1)) == nil)
    precondition(legacyVJ.change(PadCommand(action:"vjProjection",deck:0,value:1)) == nil)
    precondition(legacyVJ.change(PadCommand(action:"vjLED",deck:0,value:1)) == nil)
    state.visuals=legacyVJ
    let oldOutputs=Panel(state,page:.outputs)
    precondition(oldOutputs.page == .visuals && oldOutputs.parts.contains{$0.action=="vjScreen"})
    verifyGeometry(oldOutputs)
    precondition(changed("vjAuto",0) == .autoGroup)
    precondition(changed("vjStep",-1) == .scene(v.order.last!) && changed("vjStep",1) == .scene(v.order[1]))
    let fixed=demoVisuals(v.order[1])
    precondition(fixed.change(PadCommand(action:"vjAuto",deck:0,value:0)) == .scene(0))
    precondition(fixed.change(PadCommand(action:"vjStep",deck:0,value:1)) == .scene(v.order[2]))
    for n in [-1.0,0.25,Double(v.names.count),.greatestFiniteMagnitude,.infinity,.nan] {
        precondition(changed("vjScene",n)==nil)
    }
    precondition(changed("vjScreen",0,1)==nil && changed("vjWords",2)==nil && changed("vjStep",0)==nil)
    precondition(changed("vjMotion",1)==nil && changed("vjAuto",1)==nil && changed("vjUnknown",0)==nil)
    state.visuals=nil
    let legacy=Panel(state,page:.visuals)
    precondition(legacy.page == .decks && !legacy.parts.contains { $0.action=="openVisuals" })
    state.visuals=PadVisuals(screen:false,scene:0,names:["A","B"],order:[0,0],
                             group:"All",words:false,recognition:false,motion:"Auto")
    precondition(Panel(state,page:.scenes(4)).page == .decks)
    state.visuals=v
    let frame=try encoder.encode(state)
    precondition(frame.count<65_536)
    state=try decoder.decode(PadState.self,from:frame)
    precondition(state.visuals?.order==v.order && state.visuals?.names==v.names)
    for (assist,mashup) in [(true,false),(false,false),(true,true)] {
        state.assist=assist;state.layering=mashup
        let decks=Panel(state),rail=Panel(state,page:.visuals)
        verifyGeometry(decks);verifyGeometry(rail)
        let key=decks.parts.first { $0.action=="openVisuals" }!
        precondition(decks.destination(key) == .visuals)
        precondition(rail.destination(rail.parts.first { $0.action=="returnDJ" }!) == .decks)
        precondition(rail.destination(rail.parts.first { $0.action=="sceneBank" }!) == .scenes(0))
        let open=rail.parts.first{$0.action=="openOutputs"}!
        let outputs=Panel(state,page:rail.destination(open)!)
        verifyGeometry(outputs)
        precondition(outputs.page == .outputs && outputs.destination(outputs.parts.first{$0.action=="openVisuals"}!) == .visuals)
        let commands=(rail.parts+outputs.parts).filter { $0.action.hasPrefix("vj") }
        precondition(commands.count==11 && commands.allSatisfy { v.change($0.keyPress()) != nil })
        precondition(outputs.parts.filter{$0.action=="vjProjection" && $0.lit}.map(\.value)==[0])
        precondition(outputs.parts.first{$0.action=="vjScreen"}?.value==0)
        precondition(outputs.parts.first{$0.action=="vjLED"}?.value==1)
        let lookPage=outputs.destination(outputs.parts.first{$0.action=="openLooks"}!)
        precondition(lookPage == .looks)
        let looks=Panel(state,page:.looks)
        verifyGeometry(looks)
        precondition(looks.destination(looks.parts.first{$0.action=="openOutputs"}!) == .outputs)
        let controls=looks.parts.filter{$0.action=="vjWall" || $0.action=="vjFocus"}
        precondition(controls.count==10 && controls.filter{$0.lit}.count==2)
        precondition(controls.allSatisfy{v.change($0.keyPress()) != nil})
        var visited=[Int]()
        for bank in 0..<count {
            let scene=Panel(state,page:.scenes(bank))
            verifyGeometry(scene)
            // Style paging moves into the compact style menu. Every deck
            // target and performance action to its right keeps its location.
            if assist && !mashup {
                precondition(rail.parts.contains { $0.action=="style" && $0.enabled })
                precondition(scene.parts.contains { $0.action=="style" && $0.enabled })
            }
            for part in decks.parts where part.bounds.minY>=64 || (part.bounds.minX>=710 && part.action != "next") {
                for other in [rail,scene,outputs,looks] {
                    precondition(other.parts.contains { $0.id==part.id && $0.bounds==part.bounds },"Moved \(part.id)")
                }
            }
            let buttons=scene.parts.filter { $0.action=="vjScene" }
            for button in buttons {
                let data=try encoder.encode(button.keyPress())
                let command=try decoder.decode(PadCommand.self,from:data)
                let id=Int(button.value)
                precondition(data.count<512 && v.change(command) == .scene(id))
                precondition(button.lit == (id==v.scene))
                visited.append(id)
            }
            let pages=scene.parts.filter { $0.action=="visualPage" }
            precondition(scene.destination(pages[0]) == .scenes((bank+count-1)%count))
            precondition(scene.destination(pages[1]) == .scenes((bank+1)%count))
        }
        precondition(visited==v.order)
    }
    state.visuals=demoVisuals(v.order.last!)
    let rail=Panel(state,page:.visuals)
    precondition(rail.destination(rail.parts.first { $0.action=="sceneBank" }!) == .scenes(count-1))
    precondition(Panel(state,page:.scenes(Int.max)).page == .scenes(count-1))
    print("VJ checks passed • \(v.names.count) host scenes, \(count) banks, \(frame.count) B sample snapshot, preserved decks and takeover")
}

private func verifyBeatFX(_ original:PadState) throws {
    let variants=[("ECHO","1/2"),("DUB","3/4"),("JET","1"),("GATE","1/4"),
                  ("PAN","4"),("SPACE","HALL"),("CRUSH","8 BIT")]
    let encoder=JSONEncoder(), decoder=JSONDecoder()
    for assist in [true,false] {
        var state=original
        state.assist=assist
        let legacy=Panel(state)
        precondition(!legacy.parts.contains { ["fxNext","fxTime"].contains($0.action) })
        let wheels=legacy.parts.filter { $0.kind == .jog }.map(\.bounds)
        for i in 0...1 {
            let other=1-i
            state.decks[other].fxLabel=nil
            state.decks[other].fxBeat=nil
            state.decks[i].fxLabel=nil
            state.decks[i].fxBeat="1/2"
            precondition(Panel(state).parts.map(\.bounds)==legacy.parts.map(\.bounds))
            state.decks[i].fxLabel="DUB"
            state.decks[i].fxBeat=nil
            precondition(Panel(state).parts.map(\.bounds)==legacy.parts.map(\.bounds))
            var bounds:[CGRect]?
            for (name,beat) in variants {
                state.decks[i].fxLabel=name
                state.decks[i].fxBeat=beat
                state.decks[i].echo=name=="ECHO" ? 0:35
                let panel=Panel(try decoder.decode(PadState.self,from:encoder.encode(state)))
                verifyGeometry(panel)
                if let bounds { precondition(panel.parts.map(\.bounds)==bounds) }
                bounds=panel.parts.map(\.bounds)
                precondition(panel.parts.filter { $0.kind == .jog }.map(\.bounds)==wheels)
                let keys=panel.parts.filter { ["fxNext","fxTime"].contains($0.action) }
                precondition(keys.map(\.label)==[name,beat] && keys.map(\.deck)==[i,i])
                for (key,action) in zip(keys,["fxNext","fxTime"]) {
                    let sent=try decoder.decode(PadCommand.self,from:encoder.encode(key.keyPress()))
                    precondition(sent.action==action && sent.deck==i && sent.value==0)
                    precondition(key.tapReset(after:(key.id,0),at:0.1)==nil)
                }
                let gain=panel.parts.first { $0.action=="echo" && $0.deck==i }!
                let toggle=panel.parts.first { $0.action=="echoToggle" && $0.deck==i }!
                let tap=toggle.keyPress()
                precondition(tap.action=="echo" && tap.deck==i && tap.value==(name=="ECHO" ? 40:0))
                precondition(gain.limits==0...75 && gain.value==state.decks[i].echo)
                precondition(gain.tapReset(after:(gain.id,0),at:0.1)==0)
                precondition(gain.tapReset(after:(keys[0].id,0),at:0.1)==nil)
                precondition(panel.parts.contains { $0.deck==other && $0.action=="echo" && $0.label=="ECHO" })
            }
        }
    }
    var standalone=PadState()
    standalone.decks[0].fxLabel="JET"
    standalone.decks[0].fxBeat="2"
    verifyGeometry(Panel(standalone))
    standalone.layering=false
    verifyGeometry(Panel(standalone))
}

private func verifyPhones(_ original:PadState) throws {
    let encode = JSONEncoder(), decode = JSONDecoder()
    var mixerBounds: [CGRect]?
    for assist in [true,false] {
        var state = original
        state.assist = assist
        state.decks[1].pfl = true
        // The previous Mac advertised pflAvailable only. Its Assist mode
        // does not accept PFL, and its Manual controls must remain usable.
        state.phonesLevel = nil
        state.phonesMix = nil
        for route in [nil,false,true] as [Bool?] {
            state.pflAvailable = route
            let legacy = Panel(try decode.decode(PadState.self,from:encode.encode(state)))
            verifyGeometry(legacy)
            precondition(!legacy.parts.contains { ["phonesLevel","phonesMix"].contains($0.action) })
            let keys = legacy.parts.filter { $0.action == "pfl" }
            precondition(keys.count == (!assist && route != nil ? 2 : 0))
            precondition(keys.allSatisfy { $0.enabled == (route == true) })
        }
        state.phonesLevel = 0.62
        for route in [true,false,nil] as [Bool?] {
            state.pflAvailable = route
            let panel = Panel(try decode.decode(PadState.self,from:encode.encode(state)))
            verifyGeometry(panel)
            precondition(!panel.parts.contains { $0.action == "phonesMix" })
            let layout = panel.parts.filter { ["phonesLevel","pfl","volume","master"].contains($0.action) }.map(\.bounds)
            if let mixerBounds { precondition(mixerBounds == layout) }
            mixerBounds = layout
            let keys = panel.parts.filter { $0.action == "pfl" }
            precondition(keys.map(\.deck) == [0,1] && keys.allSatisfy { $0.enabled == (route == true) })
            precondition(keys.filter(\.lit).map(\.deck) == (route == true ? [1] : []))
            let dial = panel.parts.first { $0.action == "phonesLevel" }!
            let master = panel.parts.first { $0.action == "master" }!
            precondition(dial.enabled == (route == true) && master.enabled)
            precondition(dial.value == 0.62 && dial.limits == 0...1)
            precondition(dial.conflicts(with:dial) && keys[0].conflicts(with:keys[1]))
            precondition(!dial.conflicts(with:master) && !keys[1].conflicts(with:dial))
            precondition(dial.tapReset(after:nil,at:1) == nil)
            precondition(dial.tapReset(after:(master.id,1),at:1.1) == nil)
            precondition(dial.tapReset(after:(dial.id,1),at:1.4) == nil)
            precondition(keys[0].tapReset(after:(keys[0].id,1),at:1.2) == nil)
            guard route == true else {
                precondition(dial.tapReset(after:(dial.id,1),at:1.2) == nil)
                continue
            }
            let reset = dial.tapReset(after:(dial.id,1),at:1.2)!
            precondition(reset == 0.35 && master.resetValue == 0.45)
            let drag = dial.dragged(from:.zero,to:CGPoint(x:0,y:-dial.travel/4))
            precondition(abs(drag - 0.87) < 1e-10)
            for value in [reset,drag,0,1] {
                let command = PadCommand(action:dial.action,deck:dial.deck,value:value)
                let sent = try decode.decode(PadCommand.self,from:encode.encode(command))
                precondition(sent.action == "phonesLevel" && sent.deck == 0 && sent.value == value)
            }
        }
    }
}

private func verifyPhonesMix(_ original:PadState) throws {
    let encoder=JSONEncoder(), decoder=JSONDecoder()
    var bound:CGRect?
    for assist in [false,true] {
        var ready=original
        ready.assist=assist
        ready.pflAvailable=true
        ready.phonesLevel=0.63
        ready.phonesMix=0.28
        let legacy=Panel(ready).parts.filter { $0.action != "phonesMix" }
        var levelOnly=ready
        levelOnly.phonesMix=nil
        precondition(legacy.map(\.bounds)==Panel(levelOnly).parts.map(\.bounds))
        precondition(levelOnly.lostPhoneControls(from:ready)==["phonesMix"])
        precondition(ready.lostPhoneControls(from:levelOnly).isEmpty)
        var blendOnly=ready
        blendOnly.phonesLevel=nil
        precondition(blendOnly.lostPhoneControls(from:ready)==["phonesLevel"])
        verifyGeometry(Panel(blendOnly))
        for route in [true,false,nil] as [Bool?] {
            var state=ready
            state.pflAvailable=route
            let panel=Panel(try decoder.decode(PadState.self,from:encoder.encode(state)))
            verifyGeometry(panel)
            let knob=panel.parts.first { $0.action=="phonesMix" }!
            let gain=panel.parts.first { $0.action=="phonesLevel" }!
            let room=panel.parts.first { $0.action=="master" }!
            precondition(knob.enabled==(route==true) && knob.enabled==gain.enabled && room.enabled)
            precondition(knob.kind == .dial && knob.value==0.28 && knob.limits==0...1)
            precondition(knob.conflicts(with:knob) && !knob.conflicts(with:gain) && !knob.conflicts(with:room))
            precondition(knob.tapReset(after:(gain.id,1),at:1.1)==nil)
            precondition(knob.tapReset(after:(knob.id,1),at:1.4)==nil)
            if let bound { precondition(bound==knob.bounds) }
            bound=knob.bounds
            let reset=knob.tapReset(after:(knob.id,1),at:1.2)
            if route != true {
                precondition(reset==nil)
                precondition(state.lostPhoneControls(from:ready)==["phonesLevel","phonesMix"])
                precondition(ready.lostPhoneControls(from:state).isEmpty)
                continue
            }
            precondition(reset==0 && state.lostPhoneControls(from:ready).isEmpty)
            let drag=knob.dragged(from:.zero,to:CGPoint(x:0,y:-knob.travel/2))
            precondition(abs(drag-0.78)<1e-10)
            for value in [0,drag,1] {
                let action=PadCommand(action:knob.action,deck:knob.deck,value:value)
                let sent=try decoder.decode(PadCommand.self,from:encoder.encode(action))
                precondition(sent.action=="phonesMix" && sent.value==value && sent.deck==0)
            }
        }
        for value in [-0.5,0,1,1.5] {
            ready.phonesMix=value
            let knob=Panel(ready).parts.first { $0.action=="phonesMix" }!
            precondition(knob.value==max(0,min(1,value)))
        }
    }
}

private func pitchPreview(_ original: PadState) throws -> Panel {
    var state = original
    state.decks[0].pitchReady = false
    state.decks[0].mode = 5
    let idle = Panel(state)
    verifyGeometry(idle)
    precondition(idle.parts.filter { $0.action == "mode" && $0.value == 5 }.map(\.deck) == [0])
    precondition(idle.parts.contains { $0.action == "pitchCapture" && $0.enabled })
    precondition(idle.parts.filter { $0.kind == .pad && $0.enabled }.map(\.deck) == Array(repeating:1,count:8))
    for (part,other) in [("riff",1.0),("bass",0.0)] {
        state.decks[0].pitchPart=part
        let buttons=Panel(state).parts.filter { $0.deck==0 && $0.action=="pitchPart" }
        precondition(buttons.count==1 && buttons[0].enabled && buttons[0].value==other)
    }
    state.decks[0].pitchPrinted=true
    precondition(!Panel(state).parts.contains { $0.deck==0 && $0.action.hasPrefix("pitch") && $0.enabled })
    state.decks[0].pitchPrinted=nil
    state.decks[0].pitchBusy = true
    state.decks[0].pitchReady = true
    let waiting = Panel(state)
    verifyGeometry(waiting)
    precondition(waiting.parts.filter { $0.action.hasPrefix("pitch") && $0.enabled }.map(\.action) == ["pitchStop"])
    for (current,next) in [(0.5,1.0),(1,2),(2,4),(4,0.5)] {
        state.decks[0].pitchBusy = false
        state.decks[0].pitchBeats = current
        precondition(Panel(state).parts.contains { $0.action == "pitchBeats" && $0.enabled && $0.value == next })
    }
    for i in 0...1 {
        state.decks[i].mode = 5
        state.decks[i].pitchBusy = false
        state.decks[i].pitchReady = true
        state.decks[i].pitchBeats = i == 0 ? 0.5:2
        let key = state.decks[1-i].key
        state.decks[i].pitchKey = key
        state.decks[i].pitchPart = "riff"
        state.decks[i].pitchHint = [0,2,4,2,7]
        state.decks[i].pitchNext = i == 0 ? 2 : 7
        state.decks[i].pitchNames = i == 0 ? ["C♯","D♯","E♯","F♯","G♯","A♯","B♯","C♯"] :
                                             ["F♯","G♯","A♯","B","C♯","D♯","E♯","F♯"]
        state.decks[i].pads = (0...7).map { $0 == i*4 }
    }
    let data = try JSONEncoder().encode(state)
    let panel = Panel(try JSONDecoder().decode(PadState.self,from:data))
    verifyGeometry(panel)
    for i in 0...1 {
        let keys = panel.parts.filter { $0.deck == i }
        let notes = keys.filter { $0.kind == .pad }
        precondition(keys.filter { $0.action.hasPrefix("pitch") && $0.enabled }.count == 5)
        precondition(notes.map(\.value) == (0...7).map { Double($0) } && notes.allSatisfy(\.enabled))
        precondition(notes.map(\.label) == state.decks[i].pitchNames)
        precondition(notes.map(\.lit) == state.decks[i].pads)
        precondition(panel.state.decks[i].pitchPattern == [0,2,4,2,7])
        var bank=panel.state.decks[i]
        precondition(bank.nextPitchPad == (i==0 ? 2:7))
        bank.pitchBusy=true
        precondition(bank.nextPitchPad == nil)
        bank.pitchBusy=false;bank.pitchNext=8
        precondition(bank.nextPitchPad == nil)
        bank.pitchNext=2;bank.mode=0
        precondition(bank.nextPitchPad == nil)
    }
    return panel
}

private func verifyTiming(_ original:PadState) throws -> Panel {
    var state=original
    let mashup=Panel(state).parts.first { $0.action=="mashup" }!
    let key=mashup.bounds
    state.queueToken=63
    state.styles=["Bass Swap"]
    state.message="A → B    Bass Swap   •   4 bars"
    state.queuedMix="00:42"
    for bars in [4,8] {
        state.timing = .ready(bars)
        let panel=Panel(try JSONDecoder().decode(PadState.self,from:JSONEncoder().encode(state)))
        verifyGeometry(panel)
        let hold=panel.parts.first { $0.action=="holdPhrase" }!
        precondition(hold.bounds==key && hold.enabled && hold.label=="HOLD +\(bars) BARS")
        let tap=PadCommand(action:hold.action,deck:hold.deck,value:hold.value,queueToken:panel.state.queueToken)
        let sent=try JSONDecoder().decode(PadCommand.self,from:JSONEncoder().encode(tap))
        precondition(sent.matchesHold(63,bars:bars))
        precondition(!sent.matchesHold(64,bars:bars) && !sent.matchesHold(63,bars:12-bars))
        precondition(!PadCommand(action:"holdPhrase",deck:0,value:hold.value).matchesHold(63,bars:bars))
        for action in ["queueMix","launch","mashup"] {
            let stale=PadCommand(action:action,deck:0,value:0,queueToken:63)
            precondition(stale.acceptsQueue(63) && !stale.acceptsQueue(64))
        }
        var missingToken=state
        missingToken.queueToken=nil
        precondition(!Panel(missingToken).parts.contains { $0.action=="holdPhrase" })
    }
    let armed=Panel(state)
    for display: PadTiming in [.checking,.held(8),.held(4),.blocked("FIXED CUE"),.blocked("LAST PHRASE"),
                               .starts(1.2),.remaining(6.4)] {
        state.timing=display
        if case .starts=display {
            state.busy=true;state.canQueue=false;state.queuedMix=nil;state.launchLabel="CANCEL"
        }
        let panel=Panel(state)
        verifyGeometry(panel)
        let slot=panel.parts.first { $0.bounds==key }!
        precondition(slot.action=="timing" && !slot.enabled && slot.label==display.label)
        precondition(!panel.parts.contains { $0.action=="holdPhrase" || $0.action=="mashup" })
    }
    precondition(PadTiming.starts(1.24).label=="STARTS IN\n1.2 s")
    precondition(PadTiming.remaining(-0.05).label=="REMAINING\n0.0 s")
    return armed
}

private func verifyShelf(_ original:PadState) throws -> Panel {
    let examples = [
        ("Where Have You Been","Rihanna","128.0","Cm","Vocal Reprise","Answer the hook over the new kick"),
        ("Danza Kuduro","Don Omar, Lucenzo","130.0","C♯m","Bass Swap","Trade lows on the first downbeat"),
        ("Levels","Avicii","126.0","C♯m","Loop Swap","Match the four-beat bass pattern"),
        ("The Nights","Avicii","126.0","F♯","Echo Out","Give the next vocal a clear entrance"),
        ("One More Time","Daft Punk","123.0","D","Filter Lift","Build into the chorus"),
        ("I Gotta Feeling","The Black Eyed Peas","128.0","G","Drum Relay","Hand off on the snare")
    ]
    var sample = original
    sample.wired = true; sample.sequence = 10; sample.queueToken = 12
    sample.pickArm = PadArm(track:200,style:0,at:112.7)
    sample.shelf = PadShelf(version:9,source:1,target:1,page:1,count:12,back:false,more:true)
    var items = [PadSuggestion]()
    for i in 0..<12 {
        let t = examples[i % examples.count]
        items.append(PadSuggestion(track:i+10,style:i,title:t.0,artist:t.1,bpm:t.2,key:t.3,
            move:t.4,reason:t.5,special:i==0,word:false,at:98.5+Double(i)*5.5))
    }
    sample.suggestions = items
    sample.recommended = [0,3,5]
    sample.previewOutput = 701
    sample.trialTrack = items[1].track
    let controls = Panel(sample)
    verifyGeometry(controls)
    let open = controls.parts.first { $0.action=="openPicks" }!
    let first = Panel(sample,page:controls.destination(open)!)
    verifyGeometry(first)
    precondition(first.pickSide==1 && first.parts.filter { $0.action=="pickLoad" }.count==6)
    let trials=first.parts.filter { $0.action=="pickTrial" }
    precondition(trials.count==6 && trials.allSatisfy{$0.request?.previewOutput==701})
    precondition(trials[1].label=="STOP" && trials[1].request?.stopTrial==true && trials[0].request?.stopTrial==false)
    var noPhones=sample;noPhones.previewOutput=nil
    let legacy=Panel(noPhones,page:first.page)
    verifyGeometry(legacy)
    precondition(!legacy.parts.contains{$0.action=="pickTrial"})
    precondition(legacy.parts.filter{$0.action=="pickLoad"}.count==6)
    precondition(first.parts.filter { $0.action=="jog" }.map(\.deck)==[0])
    for key in ["cross","master","launch","queueMix","style","volume","pfl"] {
        precondition(controls.parts.filter{$0.action==key}.map(\.bounds)==first.parts.filter{$0.action==key}.map(\.bounds))
    }
    let forward = first.parts.first{ $0.action=="pickHalf" }!
    let second = Panel(sample,page:first.destination(forward)!)
    verifyGeometry(second)
    precondition(second.parts.filter{$0.action=="pickLoad"}.map(\.value)==[6,7,8,9,10,11])
    precondition(second.parts.filter{$0.action=="pickTrial"}.map(\.value)==[6,7,8,9,10,11])
    for key in first.parts+second.parts {
        guard let command = key.request else {continue}
        let packet = try JSONEncoder().encode(command)
        let roundTrip = try JSONDecoder().decode(PadCommand.self,from:packet)
        precondition(packet.count < 512 && roundTrip==command)
    }
    var next = sample
    next.sequence = 11; next.suggestions = nil
    next.decks[0].position = 100
    let advanced = next.merging(sample)!
    precondition(advanced.suggestions==items && advanced.cueLabel(items[0].at)=="PASSED")
    precondition(!Panel(advanced,page:first.page).parts.first{$0.action=="pickLoad"}!.enabled)
    let reordered = sample.merging(next)!
    precondition(reordered.suggestions==items && reordered.sequence==11 && reordered.decks[0].position==100)
    next.shelf = PadShelf(version:10,source:1,target:1,page:2,count:12,back:true,more:false)
    precondition(next.merging(sample)?.suggestions==nil && sample.merging(next)==nil)
    precondition(Panel(next,page:second.page).page == .picks(1,2,0))
    next = sample; next.pickLock="MIXING"; next.pickArm=nil
    precondition(!Panel(next,page:first.page).parts.contains { $0.enabled && ["pickPage","pickLoad","pickTrial","pickArm"].contains($0.action) })
    next.shelf=PadShelf(version:11,source:2,target:0,page:1,count:12,back:false,more:false)
    precondition(Panel(next,page:first.page).page == .decks)
    verifyGeometry(Panel(next,page:.picks(0,1,0)))
    let packet = try JSONEncoder().encode(sample)
    let copy = try JSONDecoder().decode(PadState.self,from:packet)
    precondition(copy.suggestions==items && copy.previewOutput==701 && copy.recommended==sample.recommended && packet.count < 65536)
    print("Suggested Next passed 2 banks, either side, stale cue, packet order, locks and round trips (\(packet.count) bytes with all 12 tracks)")
    return first
}

@MainActor private func draw(_ panel: Panel, to name: String) throws {
    guard !checksOnly, !manualOnly || name == "Manual", !timingOnly || name == "QueuedHold" else { return }
    let viewport = name=="Manual" || name=="QueuedHold" ? CGSize(width:1194,height:834) : Panel.size
    let fit = Panel.fittedSize(in:viewport)
    let view = ControllerFace(panel:panel,host:"Studio MacBook")
        .frame(width:fit.width,height:fit.height)
        .frame(width:viewport.width,height:viewport.height)
        .background(Color.black)
    let image = ImageRenderer(content:view).cgImage!
    let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])!
    try data.write(to:URL(fileURLWithPath:"Preview/\(name).png"))
}

@MainActor func render() throws {
    var state = PadState()
    state.assist = true
    state.styles = ["Loop Swap"]
    state.launchLabel = "MIX   A   →   B"
    state.cross = 0.24
    state.decks[0].title = "We Found Love"
    state.decks[0].duration = 215
    state.decks[0].position = 86.7
    state.decks[0].key = "F♯"
    state.decks[0].bpm = 128
    state.decks[0].playing = true
    state.decks[0].level = 0.46
    state.decks[0].dropPad = 2
    state.decks[0].pads = [true,true,true,true,true,false,false,false]
    state.decks[0].knobs = [0,0.3,-0.33,-0.14]
    state.decks[1].title = "Don’t You Worry Child"
    state.decks[1].duration = 210
    state.decks[1].position = 6.4
    state.decks[1].key = "C♯"
    state.decks[1].bpm = 128
    state.decks[1].tempo = 128/129
    state.decks[1].volume = 0.69
    state.decks[1].keyLock = true
    state.decks[1].dropPad = 1
    state.decks[1].level = 0.21
    state.decks[1].knobs = [0,0.1,-0.7,0.32]
    state.decks[1].pads = [true,true,true,true,false,false,false,false]
    let legacy = try JSONDecoder().decode(PadState.self,from:JSONEncoder().encode(state))
    let oldPanel = Panel(legacy)
    verifyGeometry(oldPanel)
    precondition(!oldPanel.parts.contains { ["mashup","stem","queueMix"].contains($0.action) })
    precondition(!oldPanel.parts.contains { ["pfl","tempoStep","quantize"].contains($0.action) })
    precondition(!oldPanel.parts.contains { $0.action == "mode" && $0.value == 5 })
    precondition(oldPanel.parts.first(where:{ $0.action == "jog" })?.bounds.width == 340)
    precondition(!oldPanel.parts.contains{$0.action=="fullAuto"})
    state.fullAuto = false
    state.layering = false
    state.mashup = "Ready"
    state.canQueue = true
    state.decks[0].stems = [1,1,1,1]
    state.decks[1].stems = [0,1,1,1]
    state.pflAvailable=true
    state.phonesLevel=0.35
    state.phonesMix=0.25
    state.decks[1].pfl=true
    try verifyPhones(state)
    try verifyPhonesMix(state)
    state.decks[0].quantized=true
    state.decks[1].quantized=false
    state.decks[0].beatIndex=2
    state.decks[0].dialLabels=["HI","MID +3 dB","LOW -9 dB","LP 9.7k"]
    state.decks[1].dialLabels=["HI","MID +1 dB","LOW -18 dB","HP 153 Hz"]
    try verifyBeatFX(state)
    state.decks[0].fxLabel = "DUB"
    state.decks[0].fxBeat = "3/4"
    state.decks[0].echo = 22
    state.decks[1].fxLabel = "GATE"
    state.decks[1].fxBeat = "1/2"
    try verifyVisuals(state)
    state.visuals=demoVisuals()
    let pitch=try pitchPreview(state)
    try draw(pitch,to:"PitchPlay")
    let hold=try verifyTiming(pitch.state)
    try draw(hold,to:"QueuedHold")
    let vjHold=Panel(hold.state,page:.visuals)
    verifyGeometry(vjHold)
    precondition(vjHold.parts.first { $0.action=="holdPhrase" }?.bounds==hold.parts.first { $0.action=="holdPhrase" }?.bounds)
    state.decks[0].pitchReady = false
    state.decks[1].pitchReady = false
    try draw(Panel(state,page:.visuals),to:"Visuals")
    try draw(Panel(state,page:.outputs),to:"ProjectionOutputs")
    try draw(Panel(state,page:.looks),to:"ProjectionLooks")
    var selected=state
    selected.visuals=demoVisuals(state.visuals!.order[2])
    try draw(Panel(selected,page:.scenes(0)),to:"SceneBank")
    try draw(verifyShelf(state),to:"SuggestedNext")
    var automatic=state
    automatic.fullAuto=true
    automatic.autoPace=AutoPace.medium.rawValue
    automatic.shelf=PadShelf(version:14,source:0,target:1,page:1,count:0,back:false,more:false)
    automatic.queuedMix="00:48"
    automatic.wired=true
    automatic.message="Full Auto    /    A → B    •    8 bars"
    let autoPanel=Panel(automatic)
    verifyGeometry(autoPanel)
    precondition(!oldPanel.parts.contains{$0.action=="autoPace"})
    for pace in AutoPace.allCases {
        var snapshot=automatic
        snapshot.autoPace=pace.rawValue
        let choice=Panel(snapshot)
        verifyGeometry(choice)
        precondition(choice.parts.first{$0.action=="autoPace"}?.label==pace.label.uppercased())
        precondition(choice.parts.first{$0.action=="launch"}?.bounds==autoPanel.parts.first{$0.action=="launch"}?.bounds)
    }
    let automaticKey=autoPanel.parts.first{$0.action=="fullAuto"}
    precondition(automaticKey?.lit==true && automaticKey?.keyPress().value==0)
    precondition(Panel(state).parts.first{$0.action=="fullAuto"}?.keyPress().value==1)
    try draw(autoPanel,to:"FullAuto")
    let panel = Panel(state)
    verifyGeometry(panel)
    precondition(panel.parts.filter { $0.label == "DROP" }.count == 2)
    precondition(panel.parts.contains { $0.action == "mashup" && $0.enabled })
    precondition(panel.parts.contains { $0.action == "queueMix" && $0.enabled && $0.label == "MIX LATER" })
    precondition(panel.parts.contains { $0.action == "launch" && $0.label == "MIX NOW" })
    for i in 0...1 {
        for action in ["stem","stemSolo"] {
            let keys = panel.parts.filter { $0.action == action && $0.deck == i }
            precondition(keys.map(\.value) == [0,1,2,3] && keys.allSatisfy(\.enabled))
        }
    }
    precondition(panel.parts.contains { $0.action == "instrumental" && $0.deck == 1 && $0.lit })
    precondition(panel.parts.contains { $0.action == "stemReset" && $0.deck == 0 && $0.lit })
    var pending = state
    pending.busy = true
    pending.canQueue = false
    pending.launchLabel = "CANCEL"
    pending.decks[1].stems = [1,1]
    let waitPanel = Panel(pending)
    verifyGeometry(waitPanel)
    precondition(waitPanel.parts.contains { $0.action == "mashup" && !$0.enabled })
    precondition(waitPanel.parts.filter { $0.action == "stem" && $0.enabled }.count == 4)
    precondition(waitPanel.parts.contains { $0.action == "launch" && $0.enabled && $0.label == "CANCEL" })
    precondition(waitPanel.parts.contains { $0.action == "queueMix" && !$0.enabled })
    var armed = state
    armed.canQueue = false
    armed.queuedMix = "IN 1:31"
    let queuePanel = Panel(armed)
    verifyGeometry(queuePanel)
    precondition(queuePanel.parts.contains { $0.action == "queueMix" && $0.lit && $0.enabled && $0.label == "IN 1:31" })
    precondition(queuePanel.parts.contains { $0.action == "launch" && $0.label == "MIX NOW" })
    precondition(panel.parts.map(\.bounds) == queuePanel.parts.map(\.bounds))
    let motion = KeyMotion()
    precondition(motion.depth(motion.begin) == 0 && motion.depth(motion.begin+0.1) == 1)
    var released = motion
    released.end = motion.begin+0.05
    precondition(released.depth(motion.begin+0.29) == 0)
    var manual = state
    manual.assist = false
    manual.phonesMix = 0
    manual.decks[0].fxLabel = "SPACE"
    manual.decks[0].fxBeat = "HALL"
    manual.decks[1].fxLabel = "CRUSH"
    manual.decks[1].fxBeat = "8 BIT"
    manual.message = "A   /   Solo Bass"
    manual.decks[1].pfl=true
    manual.decks[0].stemSolo = 2
    manual.decks[0].stems = [0,0,1,0]
    let hands=Panel(manual)
    precondition(panel.parts.filter { $0.action=="pfl" && $0.enabled }.count==2)
    precondition(hands.parts.filter { $0.action=="pfl" && $0.enabled }.count==2)
    precondition(hands.parts.filter { $0.action=="pfl" && $0.lit }.map(\.deck)==[1])
    precondition(hands.parts.filter { $0.action=="quantize" }.map(\.value)==[0,1])
    precondition(hands.parts.filter { $0.action=="tempoStep" }.map(\.value)==[-0.0002,0.0002,-0.0002,0.0002])
    try draw(hands,to:"Manual")
    var noRoute=manual
    noRoute.pflAvailable=false
    noRoute.decks[1].pfl=false
    noRoute.decks[0].bpm=0
    let disabled=Panel(noRoute)
    verifyGeometry(disabled)
    precondition(!disabled.parts.contains { $0.action=="pfl" && $0.enabled })
    precondition(!disabled.parts.contains { $0.action=="quantize" && $0.deck==0 && $0.enabled })
    var oldFrame=manual, newFrame=manual
    oldFrame.sequence=51;newFrame.sequence=52
    precondition(newFrame.follows(oldFrame) && !oldFrame.follows(newFrame) && !oldFrame.follows(oldFrame))
    precondition(oldFrame.follows(nil) && oldFrame.follows(legacy) && legacy.follows(oldFrame))
    for mode in 0...4 {
        manual.decks[0].mode = mode
        manual.decks[1].mode = mode
        let controls = Panel(manual).parts
        verifyGeometry(Panel(manual))
        precondition(!controls.contains(where: { ["style","launch","mashup","queueMix"].contains($0.action) }))
        precondition(controls.filter { $0.action == "stemSolo" && $0.lit }.map(\.value) == [2])
        precondition(controls.filter { $0.kind == .pad }.count == 16)
        precondition(controls.filter { $0.label == "DROP" }.count == (mode == 0 ? 2 : 0))
    }
    let jog = panel.parts.first(where:{$0.kind == .jog})!
    let a = CGPoint(x:jog.bounds.midX,y:jog.bounds.minY)
    let b = CGPoint(x:jog.bounds.maxX,y:jog.bounds.midY)
    precondition(abs(jog.turn(from:a,to:b) - .pi/2) < 0.000001)
    precondition(abs(jog.turn(from:b,to:a) + .pi/2) < 0.000001)
    let encoded = try JSONEncoder().encode(state)
    let decoded = try JSONDecoder().decode(PadState.self,from:encoded)
    precondition(decoded.decks[1].tempo == state.decks[1].tempo)
    precondition(decoded.decks[1].stems == state.decks[1].stems && decoded.mashup == "Ready" && decoded.canQueue == true)
    try draw(panel,to:"Controller")
    var live = state
    live.busy = true
    live.layering = true
    live.mashup = "A vocals  •  B drums + bass"
    live.cross = 0.50
    live.decks[0].stems = [1,0,0,0.64]
    live.decks[1].stems = [0,1,1,0.32]
    live.decks[1].playing = true
    let monitoring = Panel(live)
    precondition(monitoring.parts.filter { ["pfl","phonesLevel","phonesMix"].contains($0.action) && $0.enabled }.count == 4)
    live.pflAvailable = false
    live.decks[1].pfl = false
    let layered = Panel(live)
    verifyGeometry(layered)
    precondition(layered.parts.filter { $0.action == "mashupEnd" && $0.enabled }.map(\.deck) == [0,1])
    precondition(layered.parts.contains { $0.action == "takeover" && $0.enabled })
    precondition(!layered.parts.contains { ["style","next","previous","launch","mashup","queueMix"].contains($0.action) })
    try draw(layered,to:"Mashup")
    print("Passed Relay Pad layout at 4 sizes, 7 Beat FX, PFL in both modes, phones level and balance, route loss, touch conflicts, tap reset, quantize, fine tempo, packet order, bank, pitch pre-light, stem, solo, queue tokens, 4/8 bar hold, timers, mashup, compatibility, motion and jog checks")
}
try MainActor.assumeIsolated { try render() }
