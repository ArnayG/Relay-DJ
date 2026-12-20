import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// A separate pad bank feeding the master after the deck crossfader.
/// The main queue owns state. File decoding runs serially away from the audio callback.
final class Sampler {
    private final class Pad {
        let voice=AVAudioPlayerNode()
        var url:URL?
        var audio:AVAudioPCMBuffer?
        var ticket=0
        var playing=false
        var loading=false
        func stop(){
            ticket += 1
            playing=false
            voice.stop()
        }
    }
    private let pads=(0..<8).map{_ in Pad()}
    private let queue=DispatchQueue(label:"local.sampler.decode",qos:.utility)
    private let settings:UserDefaults
    private var level:Float
    private var connected=false

    init(settings:UserDefaults = .standard) {
        self.settings=settings
        level=(settings.object(forKey:"samples.level") as? NSNumber)?.floatValue ?? 0.45
        level=min(1,max(0,level))
    }

    func connect(to engine:AVAudioEngine,destination:AVAudioNode?=nil){
        guard !connected else{return}
        connected=true
        let paths=settings.stringArray(forKey:"samples.files") ?? []
        for (index,pad) in pads.enumerated(){
            engine.attach(pad.voice)
            engine.connect(pad.voice,to:destination ?? engine.mainMixerNode,format:stereo)
            pad.voice.volume=level
            if index<paths.count,!paths[index].isEmpty {
                let url=URL(fileURLWithPath:paths[index])
                pad.url=url
                assign(url,to:index)
            }
        }
    }

    private func save(){
        settings.set(pads.map{$0.url?.path ?? ""},forKey:"samples.files")
    }

    func assign(_ url:URL,to index:Int,in booth:Booth?=nil){
        guard pads.indices.contains(index) else{return}
        let pad=pads[index]
        pad.stop();pad.loading=true
        let ticket=pad.ticket
        queue.async { [weak self,weak booth] in
            let result=Result{try Track(title:"Sample",genre:"",bpm:0,file:url,index:index).decode()}
            DispatchQueue.main.async { [weak self,weak booth] in
                guard let self, ticket==pad.ticket else{return}
                pad.loading=false
                switch result {
                case .success(let pcm):
                    pad.audio=pcm
                    pad.url=url
                    self.save()
                    booth?.message="Pad \(index+1) • "+url.deletingPathExtension().lastPathComponent
                case .failure:
                    booth?.message="Unable to read "+url.lastPathComponent
                }
            }
        }
    }

    private func select(_ index:Int,in booth:Booth){
        let dialog=NSOpenPanel()
        dialog.allowedContentTypes=[.audio]
        dialog.message="Choose a local sound for pad \(index+1)."
        dialog.prompt="Assign"
        dialog.begin{[weak booth,weak self] response in
            if response == .OK,let url=dialog.url {self?.assign(url,to:index,in:booth)}
        }
    }

    func trigger(_ index:Int,in booth:Booth){
        guard pads.indices.contains(index) else{return}
        connect(to:booth.engine)
        let pad=pads[index]
        if NSEvent.modifierFlags.contains(.option){
            pad.stop();pad.loading=false;pad.audio=nil;pad.url=nil;save()
            booth.message="Cleared pad \(index+1)"
            return
        }
        if NSEvent.modifierFlags.contains(.shift) {select(index,in:booth);return}
        if pad.loading {return}
        if pad.playing {pad.stop();return}
        guard let audio=pad.audio else {select(index,in:booth);return}
        guard booth.ready() else{return}
        pad.stop()
        let ticket=pad.ticket
        pad.playing=true
        pad.voice.scheduleBuffer(audio,completionCallbackType:.dataPlayedBack){ [weak pad] _ in
            DispatchQueue.main.async {
                if let pad,pad.ticket==ticket {pad.playing=false}
            }
        }
        pad.voice.play()
    }

    var hasVoices:Bool {pads.contains{$0.playing}}
    func stopAll(){
        for pad in pads where pad.playing {pad.stop()}
    }

    private func adjust(_ diff:Float){
        level=max(0,min(1,level+diff))
        for pad in pads {pad.voice.volume=level}
        settings.set(level,forKey:"samples.level")
    }

    func draw(in booth:Booth){
        text("SAMPLES",14,580,11,muted,106)
        booth.button("Load",R(x:14,y:595,width:48,height:27),white,false,11){[weak self,weak booth] in
            if let booth {self?.bankPanel(booth,saveBank:false)}
        }
        booth.button("Save",R(x:66,y:595,width:48,height:27),white,false,11){[weak self,weak booth] in
            if let booth {self?.bankPanel(booth,saveBank:true)}
        }
        for (i,pad) in pads.enumerated(){
            let prefix=String(i+1)
            let title:String
            if pad.loading {title=prefix+"  …"}
            else if let url=pad.url {
                let name=String(url.deletingPathExtension().lastPathComponent.prefix(6))
                title=prefix+(pad.audio==nil ? " ! ":pad.playing ? " ▪ ":"  ")+name
            } else {title=prefix+"  +"}
            booth.button(title,R(x:122+Double(i)*82,y:586,width:78,height:35),white,pad.playing,11){[weak booth,weak self] in
                if let booth {self?.trigger(i,in:booth)}
            }
        }
        booth.button("STOP ALL",R(x:783,y:586,width:85,height:35),white,false,11){[weak self] in self?.stopAll()}
        booth.button("−",R(x:879,y:586,width:33,height:35)){[weak self] in self?.adjust(-0.05)}
        text("LEVEL",914,586,10,muted,62,.center)
        text("\(Int((level*100).rounded()))%",914,600,14,white,62,.center,true)
        booth.button("+",R(x:979,y:586,width:34,height:35)){[weak self] in self?.adjust(0.05)}
    }
}

// Interchange with the first eight Mixxx sampler groups. Store references only.
extension Sampler {
    func bankXML() -> Data {
        let root=XMLElement(name:"samplerbank")
        for (i,pad) in pads.enumerated(){
            let node=XMLElement(name:"sampler")
            node.addAttribute(XMLNode.attribute(withName:"group",stringValue:"[Sampler\(i+1)]") as! XMLNode)
            if let path=pad.url?.path {
                node.addAttribute(XMLNode.attribute(withName:"location",stringValue:path) as! XMLNode)
            }
            root.addChild(node)
        }
        return XMLDocument(rootElement:root).xmlData(options:.nodePrettyPrint)
    }

    static func bankURLs(_ data:Data)throws -> [Int:String] {
        let invalid=CocoaError(.fileReadCorruptFile)
        guard data.count<=1024*1024,let raw=String(data:data,encoding:.utf8),
              !raw.contains("<!ENTITY") else {throw invalid}
        let doc=try XMLDocument(data:data,options:.nodeLoadExternalEntitiesNever)
        guard let root=doc.rootElement(),root.name=="samplerbank" else{throw invalid}
        var entries=[Int:String]()
        for node in root.elements(forName:"sampler"){
            guard let group=node.attribute(forName:"group")?.stringValue,
                  let index=(0..<8).first(where:{group=="[Sampler\($0+1)]"}) else{continue}
            let path=node.attribute(forName:"location")?.stringValue ?? ""
            guard path.isEmpty || (path.hasPrefix("/") && !path.hasPrefix("//")) else{throw invalid}
            entries[index]=path
        }
        guard !entries.isEmpty else {throw invalid}
        return entries
    }

    private func bankPanel(_ booth:Booth,saveBank:Bool){
        let panel:NSSavePanel=saveBank ? NSSavePanel():NSOpenPanel()
        panel.allowedContentTypes=[.xml]
        if saveBank {
            panel.nameFieldStringValue="Sampler Bank.xml"
            panel.message="Save local sample paths without copying audio."
        } else {panel.message="Load the first eight Mixxx sampler slots."}
        panel.begin{[weak self,weak booth] response in
            guard let self,let booth,response == .OK,let url=panel.url else{return}
            do {
                if saveBank {
                    try self.bankXML().write(to:url,options:.atomic)
                    booth.message="Saved sampler bank"
                }else{
                    let entries=try Sampler.bankURLs(Data(contentsOf:url))
                    for (i,path) in entries {
                        let pad=self.pads[i]
                        pad.stop();pad.loading=false;pad.audio=nil;pad.url=nil
                        if !path.isEmpty {
                            let location=URL(fileURLWithPath:path)
                            pad.url=location
                            self.assign(location,to:i,in:booth)
                        }
                    }
                    self.save()
                    booth.message="Loaded \(entries.count) sampler slots"
                }
            } catch {booth.message="Could not \(saveBank ? "save":"open") sampler bank"}
        }
    }
}
