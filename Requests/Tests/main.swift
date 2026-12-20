import SwiftUI
import AppKit
import WebKit

let input="title=Mr.+Brightside&artist=The+Killers"
let prefix="POST /event HTTP/1.1\r\nHost: 127.0.0.1:9999\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: \(input.utf8.count)\r\n"
func parse(_ request:String) -> RequestHTTP.Parse {RequestHTTP.parse(Data(request.utf8),host:"127.0.0.1:9999",path:"/event")}
guard case .valid(let packet)=parse(prefix+"\r\n"+input),let item=packet.request else{fatalError()}
precondition(item.title=="Mr. Brightside" && item.artist=="The Killers")
guard case .incomplete=parse(prefix+"\r\n"+"title") else{fatalError()}
guard case .invalid=parse(prefix+"Origin: http://localhost\r\n\r\n"+input) else{fatalError()}
guard case .invalid=parse(prefix+"Transfer-Encoding: chunked\r\n\r\n"+input) else{fatalError()}
guard case .invalid=parse("GET /event HTTP/1.1\r\nHost: junk\r\n\r\n") else{fatalError()}
precondition(RequestHTTP(method:"POST",body:Data("title=%00".utf8)).request==nil)
precondition(RequestHTTP(method:"POST",body:Data("title=".appending(String(repeating:"x",count:97)).utf8)).request==nil)
precondition(RequestRoom.isPrivate("192.168.1.1") && !RequestRoom.isPrivate("172.32.1.1"))
var limit=RequestLimit()
precondition(limit.admit(1,item.key,at:5) && !limit.admit(1,item.key,at:55))
precondition(limit.admit(1,"different",at:55) && limit.admit(2,item.key,at:55))
let song=RequestSong(id:8,title:"Mr Brightside",artist:"The Killers")
precondition(item.match([song])?.id==8 && item.match([song,song])==nil)
let window=SongRequests()
precondition(window.add(item) && window.add(item) && window.queue.first?.votes==2)
window.accept(item.id);precondition(window.queue.first?.accepted==true)
precondition(window.approvals.isEmpty)
var local=song;local.localKey="local-recording";local.localStamp="first-mix"
window.updateLibrary([local],hidden:[])
window.approve(item.id,match:song)
precondition(window.approvals.isEmpty)
window.approve(item.id,match:local)
let first=window.approvals[item.id]!
precondition(window.permits(first) && window.add(item) && window.permits(first))
window.revoke(item.id)
window.approve(item.id,match:local)
precondition(!window.permits(first))
var replaced=local;replaced.localStamp="different-mix"
window.updateLibrary([replaced],hidden:[])
precondition(window.approvals.isEmpty)
window.updateLibrary([local],hidden:[])
window.approve(item.id,match:local)
var different=local;different.localKey="another-edition"
window.updateLibrary([different],hidden:[])
precondition(window.approvals.isEmpty)
window.updateLibrary([local,different],hidden:[])
window.approve(item.id,match:local)
precondition(window.approvals.isEmpty)
window.updateLibrary([local],hidden:[])
window.approve(item.id,match:local)
window.remove(item.id);precondition(window.queue.isEmpty && window.approvals.isEmpty)
precondition(window.add(item))
window.approve(item.id,match:local)
window.updateLibrary([],hidden:[local])
precondition(window.queue.isEmpty && window.approvals.isEmpty)
print("Guest parsing, limits, matching, pins, duplicate votes, approval binding, revocation, hidden songs and dismissal passed.")
if CommandLine.arguments.contains("--preview"){
    _=NSApplication.shared
    func image(_ data:NSImage,_ title:String){
        let rep=NSBitmapImageRep(data:data.tiffRepresentation!)!
        try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"Requests/Preview/"+title+".png"))
    }
    window.sample()
    let view=NSHostingView(rootView:RequestPanel(model:window).frame(width:900,height:536))
    view.frame=NSRect(x:0,y:0,width:900,height:536)
    let holder=NSWindow(contentRect:view.frame,styleMask:[.titled],backing:.buffered,defer:false)
    holder.contentView=view
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until:Date().addingTimeInterval(0.3))
    let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
    view.cacheDisplay(in:view.bounds,to:rep)
    try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"Requests/Preview/Booth.png"))
    let page=WKWebView(frame:NSRect(x:0,y:0,width:390,height:790))
    page.loadHTMLString(GuestPage.form,baseURL:nil)
    RunLoop.current.run(until:Date().addingTimeInterval(1.8))
    var done=false
    page.takeSnapshot(with:nil){shot,error in
        if let shot {image(shot,"Guest")}else{print(error!)}
        done=true
    }
    let until=Date().addingTimeInterval(8)
    while !done && Date()<until {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
    precondition(done)
    print("Saved samples in Requests/Preview.")
    exit(0)
}
if CommandLine.arguments.contains("--local"){
    let room=RequestRoom()
    var url:String?,count=0
    room.onRequest={received in precondition(received.title==item.title);count+=1;return true}
    room.onLink={address,info in print(info);url=address}
    room.start("127.0.0.1")
    let limit=Date().addingTimeInterval(5)
    while url==nil && Date()<limit {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
    guard let url else{print("Loopback unavailable");exit(2)}
    func visit(_ target:String,_ post:Bool,_ expected:Int){
        var req=URLRequest(url:URL(string:target)!,timeoutInterval:4)
        if post {req.httpMethod="POST";req.httpBody=Data(input.utf8);req.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")}
        let gate=DispatchSemaphore(value:0)
        URLSession.shared.dataTask(with:req){data,res,error in
            defer {gate.signal()}
            let status=(res as? HTTPURLResponse)?.statusCode
            print(post ? "POST":"GET",status ?? 0,error?.localizedDescription ?? "")
            precondition(status==expected)
            if let data {precondition(!String(decoding:data,as:UTF8.self).contains("Mr. Brightside"))}
        }.resume()
        while gate.wait(timeout:.now()) != .success {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
    }
    visit(url,false,200)
    visit(url+"wrong",true,404)
    visit(url,true,200)
    visit(url,true,429)
    precondition(count==1)
    room.stop()
    print("Loopback room passed.")
}
