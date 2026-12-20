import SwiftUI
import MultipeerConnectivity

@main struct RelayPad: App {
    @StateObject private var link = PadLink()
    @Environment(\.scenePhase) private var scene
    var body: some Scene {
        WindowGroup {
            // Keep the scene lifecycle attached to a stable container when the
            // first state packet replaces the pairing screen with live decks.
            ZStack {
                if let state = link.state, let peer = link.selected {
                    LiveController(state:state,host:peer.displayName,link:link)
                } else {
                    Pairing(link:link)
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(Color.black.ignoresSafeArea())
            .preferredColorScheme(.dark)
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
            .onChange(of:scene) { phase in
                if phase == .active && link.selected == nil { link.search() }
                if phase == .inactive { link.send(PadCommand(action:"release",deck:0,value:0)) }
                if phase == .background { link.stop() }
            }
            .onAppear { if link.selected == nil && scene == .active { link.search() } }
        }
    }
}
private struct LiveController: View {
    let state: PadState
    let host: String
    let link: PadLink
    @State private var pressed = [String:Double]()
    @State private var motions = [String:KeyMotion]()
    @State private var confirm = false
    @State private var choosing = false
    @State private var choosingPace = false
    @State private var page = Panel.Page.decks
    var body: some View {
        let panel=Panel(state,page:page)
        GeometryReader { proxy in
            let size = Panel.fittedSize(in:proxy.size)
            ZStack {
                ControllerFace(panel:panel,host:host,pressed:pressed,motions:motions)
                TouchLayer(panel:panel,pressed:$pressed,motions:$motions,send:link.send,
                           disconnect:{ confirm = true },chooseStyle:{ choosing = true },choosePace:{ choosingPace = true },showPage:{ page=$0 })
            }
            .frame(width:size.width,height:size.height)
            .position(x:proxy.size.width/2,y:proxy.size.height/2)
        }
        .onChange(of:panel.page) { normalized in
            if normalized != page { page = normalized }
        }
        .alert("Disconnect from \(host)?",isPresented:$confirm) {
            Button("Keep playing",role:.cancel) {}
            Button("Disconnect",role:.destructive) { link.search() }
        } message: { Text("Playback stays on your Mac.") }
        .confirmationDialog("Full Auto pace",isPresented:$choosingPace,titleVisibility:.visible) {
            ForEach(AutoPace.allCases,id:\.rawValue) { pace in
                Button((state.autoPace==pace.rawValue ? "✓  ":"")+pace.label+"   ·   "+pace.description) {
                    link.send(PadCommand(action:"autoPace",deck:0,value:Double(pace.rawValue)))
                }
            }
            Button("Cancel",role:.cancel) {}
        }
        .sheet(isPresented:$choosing) {
            NavigationStack {
                List(panel.state.styles.indices,id:\.self) { i in
                    Button {
                        link.send(PadCommand(action:"style",deck:0,value:Double(i)))
                        choosing = false
                    } label: {
                        HStack {
                            Text(panel.state.styles[i])
                            Spacer()
                            if panel.state.recommended?.contains(i)==true {
                                Image(systemName:"star.fill").foregroundStyle(.mint).accessibilityLabel("Recommended")
                            }
                            if panel.state.style == i { Image(systemName:"checkmark") }
                        }
                    }
                }
                .navigationTitle("Transition")
                .toolbar { Button("Cancel") { choosing = false } }
            }
        }
    }
}
private struct Pairing: View {
    @ObservedObject var link: PadLink
    var body: some View {
        ZStack {
            ControllerFace(panel:Panel(PadState()),host:"Offline")
                .aspectRatio(1.5,contentMode:.fit).opacity(0.26).blur(radius:1.5)
            VStack(alignment:.leading,spacing:18) {
                Text("RELAY   /   CONTROLLER").font(.system(.headline,design:.monospaced)).foregroundColor(.orange)
                Text("Connect your Mac").font(.largeTitle.bold())
                Text("In Relay on the Mac, press ⌘I to enable the iPad controller. Allow Local Network access on both devices.")
                    .fixedSize(horizontal:false,vertical:true)
                Divider()
                Text(link.status).foregroundColor(.secondary)
                if link.selected == nil && !link.hosts.isEmpty {
                    ScrollView {
                        VStack {
                            ForEach(link.hosts,id:\.self) { peer in
                                Button { link.connect(peer) } label: {
                                    Label(peer.displayName,systemImage:"laptopcomputer")
                                        .frame(maxWidth:.infinity,minHeight:46)
                                }.buttonStyle(.bordered)
                            }
                        }
                    }.frame(height:min(128,CGFloat(link.hosts.count)*66))
                }
                HStack {
                    Text(link.local.displayName).monospacedDigit()
                    Spacer()
                    Button(link.selected == nil ? "Search again" : "Cancel") { link.search() }
                        .buttonStyle(.bordered)
                }
            }.padding(28).frame(width:480).background(Color(white:0.12),in:RoundedRectangle(cornerRadius:12))
        }
        .tint(.orange)
    }
}
