import AppKit
import SwiftUI
import CoreImage.CIFilterBuiltins

final class SongRequests:NSObject,NSWindowDelegate,ObservableObject {
    private let room=RequestRoom()
    private var panel:NSWindow?
    private var excluded=[RequestSong]()
    private var finder:((Int)->Void)?
    @Published private(set) var library=[RequestSong]()
    @Published private(set) var queue=[RequestedTrack]()
    @Published private(set) var approvals=[UUID:RequestApproval]()
    @Published private(set) var status="Connect phones to the Mac’s Wi-Fi."
    @Published private(set) var link:String?
    @Published private(set) var qr:NSImage?
    @Published private(set) var active=false
    @Published private(set) var addresses=[String]()
    @Published var selected=""
    @Published var large=false
    override init(){
        super.init()
        room.allowed={ [weak self] item in self?.allowed(item) ?? false }
        room.onRequest={ [weak self] item in self?.add(item) ?? false }
        room.onLink={ [weak self] url,info in
            guard let self else{return}
            self.link=url;self.active=url != nil;self.status=info
            self.qr=url.flatMap(Self.code)
            if url==nil {self.large=false}
        }
    }

    private func allowed(_ item:RequestedTrack)->Bool {
        if excluded.isEmpty {return true}
        if item.match(library) != nil {return true}
        return !excluded.contains{item.match([$0]) != nil}
    }
    func updateLibrary(_ songs:[RequestSong],hidden:[RequestSong]) {
        excluded=hidden;library=songs
        let kept=queue.filter(allowed)
        if kept.count != queue.count {queue=kept}
        approvals=approvals.filter{ id,grant in kept.first(where:{$0.id==id})?.match(songs)==grant.song }
    }
    func show(tracks:[RequestSong],find:@escaping(Int)->Void){
        if tracks != library {updateLibrary(tracks,hidden:excluded)}
        finder=find
        if !active {refresh()}
        if panel==nil {
            let host=NSHostingController(rootView:RequestPanel(model:self))
            let w=NSWindow(contentViewController:host)
            w.title="Relay   •   Song Requests"
            w.styleMask=[.titled,.closable,.miniaturizable,.resizable]
            w.contentMinSize=NSSize(width:795,height:480)
            w.setContentSize(NSSize(width:900,height:536))
            w.appearance=NSAppearance(named:.darkAqua)
            w.isReleasedWhenClosed=false
            w.center();w.delegate=self;panel=w
        }
        panel?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification:Notification){stop()}
    func refresh(){
        addresses=RequestRoom.networks()
        if !addresses.contains(selected){selected=addresses.first ?? ""}
        status=selected.isEmpty ? "Join a private Wi-Fi network, then refresh.":"Connect phones to the Mac’s Wi-Fi."
    }
    func start(){
        guard !active else{return}
        active=true;status="Opening the request line…"
        room.start(selected)
    }
    func stop(){
        room.stop()
        link=nil;qr=nil;active=false;large=false
        status="Requests closed. Start for a new code."
    }
    func copyLink(){
        if let link {NSPasteboard.general.clearContents();NSPasteboard.general.setString(link,forType:.string)}
    }
    @discardableResult func add(_ item:RequestedTrack)->Bool {
        guard allowed(item) else{return false}
        if let n=queue.firstIndex(where:{$0.key==item.key}){queue[n].votes+=1;return true}
        guard queue.count<100 else{return false}
        queue.append(item);return true
    }
    func remove(_ id:UUID){revoke(id);queue.removeAll{$0.id==id}}
    func revoke(_ id:UUID){approvals[id]=nil}
    func approve(_ id:UUID,match song:RequestSong) {
        guard song.localKey != nil,song.localStamp?.isEmpty==false,approvals[id]==nil,
              queue.first(where:{$0.id==id})?.match(library)==song else{return}
        approvals[id]=RequestApproval(request:id,song:song)
    }
    func permits(_ grant:RequestApproval)->Bool {
        // updateLibrary and remove revoke any grant whose match changes.
        // Avoid a full fuzzy library scan per menu item and per commit.
        approvals[grant.request]==grant
    }
    func accept(_ id:UUID){
        guard let i=queue.firstIndex(where:{$0.id==id}) else{return}
        queue[i].accepted.toggle()
    }
    func find(_ track:Int){
        finder?(track)
        // Keep the listener alive when the DJ returns to the decks.
        panel?.miniaturize(nil)
    }
    static func code(_ url:String)->NSImage? {
        let filter=CIFilter.qrCodeGenerator()
        filter.message=Data(url.utf8);filter.correctionLevel="M"
        guard let result=filter.outputImage?.transformed(by:CGAffineTransform(scaleX:14,y:14)),
              let image=CIContext().createCGImage(result,from:result.extent) else{return nil}
        return NSImage(cgImage:image,size:result.extent.size)
    }
    #if REQUEST_PREVIEW
    func sample(){
        link="http://127.0.0.1:9999/sample";qr=Self.code(link!)
        active=true;status="Requests open for 3 hours"
        library=[RequestSong(id:0,title:"We Found Love ft. Calvin Harris",artist:"Rihanna"),RequestSong(id:1,title:"Mr. Brightside",artist:"The Killers")]
        queue=[RequestedTrack(title:"Mr. Brightside",artist:"The Killers",votes:4,accepted:true),RequestedTrack(title:"We Found Love",artist:"Rihanna",votes:3),RequestedTrack(title:"Where You Are",artist:"John Summit"),RequestedTrack(title:"I Like It",artist:"Cardi B")]
    }
    #endif
}

struct RequestPanel:View {
    @ObservedObject var model:SongRequests
    private let amber=Color(red:1,green:0.68,blue:0.33)
    private let cyan=Color(red:0.40,green:0.74,blue:0.85)
    private let ink=Color(white:0.072)
    private let face=Color(white:0.144)
    private let din=Font.custom("DINAlternate-Bold",size:17)
    var body:some View {
        VStack(spacing:0){
            HStack(spacing:13){
                Text("RELAY").font(.custom("HelveticaNeue-CondensedBlack",size:24))
                Circle().fill(model.link==nil ? Color.secondary:Color.green).frame(width:8,height:8)
                Text(model.status).font(.body)
                Spacer()
                if model.active {
                    Button(model.large ? "Show requests":"Enlarge QR"){model.large.toggle()}.disabled(model.qr==nil)
                    Button("Stop requests"){model.stop()}
                }else{
                    Button("Refresh Wi-Fi"){model.refresh()}
                    Button("Start requests"){model.start()}.disabled(model.selected.isEmpty)
                        .buttonStyle(.borderedProminent).tint(cyan).foregroundColor(.black)
                }
            }
            .padding(16).background(LinearGradient(colors:[Color(white:0.24),face],startPoint:.top,endPoint:.bottom))
            Divider()
            if model.large {
                VStack(spacing:22){
                    Text("Scan to request a song").font(.custom("HelveticaNeue-Medium",size:36))
                    code
                    Text("Stay on the same Wi-Fi as the DJ.").font(.title2)
                }.padding(24).frame(maxWidth:.infinity,maxHeight:.infinity)
            }else{
                HStack(spacing:0){
                    VStack(alignment:.leading,spacing:14){
                        Text("GUEST ACCESS").font(din).foregroundColor(cyan)
                        if model.qr != nil {
                            code.frame(width:230,height:230)
                            Button("Copy guest link"){model.copyLink()}
                            Text("Scan on the same Wi-Fi. If your campus blocks device connections, try a private hotspot.")
                                .foregroundColor(.secondary)
                        }else{
                            Text("Share a QR code").font(.title2).bold()
                            Text("Guests enter a track and artist on their phone. They can’t browse your files or control playback.")
                            if !model.addresses.isEmpty {
                                Picker("Mac address",selection:$model.selected){
                                    ForEach(model.addresses,id:\.self){a in Text(a).tag(a)}
                                }.disabled(model.active)
                            }
                            Text("Use trusted Wi-Fi. The link uses local HTTP and expires after three hours.").foregroundColor(.secondary)
                        }
                        Spacer(minLength:4)
                        Text("Minimize to keep taking requests. Closing this window stops the link.")
                            .font(.callout).foregroundColor(.secondary)
                    }.padding(18).frame(width:269,alignment:.leading).background(face)
                    Divider()
                    VStack(spacing:0){
                        HStack{
                            Text("REQUESTS   \(model.queue.count)").font(din).foregroundColor(amber)
                            Spacer()
                            Text("Approve a match, then right-click a song in a stopped set.").font(.callout).foregroundColor(.secondary)
                        }.padding(14).background(face)
                        if model.queue.isEmpty {
                            Spacer()
                            Text("No requests yet").font(.title2)
                            Text(model.active ? "New songs will appear here.":"Start requests to share the guest link.")
                                .foregroundColor(.secondary).padding(.top,5)
                            Spacer()
                        }else{
                            ScrollView {
                                LazyVStack(spacing:0){
                                    ForEach(model.queue.sorted{$0.accepted && !$1.accepted}){item in
                                        row(item)
                                        Divider()
                                    }
                                }
                            }
                        }
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
        }.background(ink).preferredColorScheme(.dark)
    }
    @ViewBuilder private var code:some View {
        if let qr=model.qr {
            Image(nsImage:qr).interpolation(.none).resizable().aspectRatio(1,contentMode:.fit)
                .padding(22).background(Color.white).aspectRatio(1,contentMode:.fit)
                .accessibilityLabel("Scan to request a song")
        }
    }
    private func row(_ item:RequestedTrack)->some View {
        let song=item.match(model.library)
        let approved=model.approvals[item.id] != nil
        return HStack(spacing:9){
            Text("×\(item.votes)").font(din).foregroundColor(cyan).frame(width:32)
            VStack(alignment:.leading,spacing:3){
                Text(item.title).font(.custom("HelveticaNeue-Medium",size:16)).lineLimit(1)
                Text(item.artist.isEmpty ? "Artist unspecified":item.artist).foregroundColor(.secondary).lineLimit(1)
                Text(song.map{"Library • "+$0.title+" / "+$0.artist} ?? "No unique library match")
                    .font(.callout).foregroundColor(song==nil ? .secondary:cyan).lineLimit(1)
            }
            Spacer(minLength:4)
            Button(item.accepted ? "Unpin":"Pin"){model.accept(item.id)}.foregroundColor(item.accepted ? amber:.primary)
            Button("Find"){if let song {model.find(song.id)}}.disabled(song==nil)
            Button(approved ? "Revoke":"Approve"){
                if approved {model.revoke(item.id)}
                else if let song {model.approve(item.id,match:song)}
            }.foregroundColor(approved ? cyan:.primary).disabled(!approved && (song?.localKey==nil || song?.localStamp?.isEmpty != false))
             .help(approved ? "Remove permission for new set edits. Saved copies stay intact.":"Allow this local recording in a prepared set. This never starts playback.")
            Button("Dismiss"){model.remove(item.id)}
        }.padding(12).background(item.accepted ? Color(red:0.22,green:0.18,blue:0.13):ink)
    }
}
