import Foundation
import Network
import Darwin

struct RequestSong: Identifiable,Equatable {
    let id: Int, title: String, artist: String
    // Local only. The guest form never receives the library or a file key.
    var localKey:String?,localStamp:String?
}

// Granted explicitly by the DJ. A revoke followed by a new approval must
// invalidate menu items and edits that were started with the older grant.
struct RequestApproval:Equatable {
    let token=UUID()
    let request:UUID,song:RequestSong
}

struct RequestedTrack: Identifiable {
    let id = UUID()
    let title: String, artist: String
    var votes = 1
    var accepted = false

    static func normalized(_ text: String) -> String {
        text.folding(options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter{ !$0.isEmpty }.joined(separator:" ")
    }

    var key: String { Self.normalized(title) + "/" + Self.normalized(artist) }

    func match(_ tracks:[RequestSong]) -> RequestSong? {
        let query=Self.normalized(title), by=Self.normalized(artist)
        guard !query.isEmpty else{return nil}
        var best:RequestSong?,score=0,tied=false
        for t in tracks {
            let name=Self.normalized(t.title), performer=Self.normalized(t.artist)
            let exact=name==query
            let partial=query.count>=4 && (" "+name+" ").contains(" "+query+" ")
            guard exact || partial else{continue}
            let artistExact=by==performer
            if !by.isEmpty && !artistExact && !(" "+performer+" ").contains(" "+by+" "){continue}
            let rank=(exact ? 4:2)+(artistExact ? 1:0)
            if rank>score {best=t;score=rank;tied=false}
            else if rank==score {tied=true}
        }
        return tied ? nil:best
    }
}

struct RequestHTTP {
    let method:String, body: Data
    enum Parse {case incomplete, invalid, valid(RequestHTTP)}

    // One short, non-chunked browser form per connection. Reject conflicting
    // framing, any other path and requests directed to a different host.
    static func parse(_ data:Data, host:String, path:String) -> Parse {
        guard data.count<=12_288 else{return .invalid}
        guard let end=data.range(of:Data("\r\n\r\n".utf8)) else {
            return data.count<8192 ? .incomplete:.invalid
        }
        guard end.lowerBound<=8192,
              let text=String(data:data[..<end.lowerBound],encoding:.utf8) else{return .invalid}
        let lines=text.components(separatedBy:"\r\n")
        let start=lines[0].split(separator:" ")
        guard start.count==3,start[1]==path,start[2]=="HTTP/1.1",
              start[0]=="GET" || start[0]=="POST" else{return .invalid}
        var fields=[String:String]()
        for header in lines.dropFirst() {
            guard let i=header.firstIndex(of:":") else{return .invalid}
            let key=header[..<i].lowercased()
            guard !key.isEmpty,fields[key]==nil else{return .invalid}
            fields[key]=header[header.index(after:i)...].trimmingCharacters(in:.whitespaces)
        }
        guard fields["host"]==host,fields["transfer-encoding"]==nil else{return .invalid}
        let post=start[0]=="POST"
        if post {
            guard fields["content-type"]?.lowercased()=="application/x-www-form-urlencoded",
                  fields["content-length"] != nil,
                  fields["origin"]==nil || fields["origin"]=="http://"+host else{return .invalid}
        }
        guard let count=Int(fields["content-length"] ?? "0"),(0...4096).contains(count),post || count==0 else{return .invalid}
        let body=data[end.upperBound...]
        if body.count<count {return .incomplete}
        guard body.count==count else{return .invalid}
        return .valid(RequestHTTP(method:String(start[0]),body:Data(body)))
    }
    var request: RequestedTrack? {
        guard method=="POST",let raw=String(data:body,encoding:.utf8) else{return nil}
        var values=[String:String]()
        for part in raw.split(separator:"&"){
            let pair=part.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
            guard pair.count==2 else{return nil}
            let key=String(pair[0])
            guard key=="title" || key=="artist",values[key]==nil,
                  let value=String(pair[1]).replacingOccurrences(of:"+",with:" ").removingPercentEncoding,
                  value.count<=96,value.rangeOfCharacter(from:.controlCharacters)==nil else{return nil}
            values[key]=value.trimmingCharacters(in:.whitespacesAndNewlines)
        }
        guard let name=values["title"],!RequestedTrack.normalized(name).isEmpty else{return nil}
        return RequestedTrack(title:name,artist:values["artist"] ?? "")
    }

    static func response(_ code:Int,_ page:String) -> Data {
        let reason=[200:"OK",400:"Bad Request",404:"Not Found",429:"Too Many Requests",503:"Service Unavailable"][code] ?? "Error"
        let headers=["HTTP/1.1 \(code) \(reason)","Connection: close","Content-Type: text/html; charset=utf-8","Content-Length: \(page.utf8.count)","Cache-Control: no-store","X-Content-Type-Options: nosniff","Referrer-Policy: no-referrer","Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"]
        return Data((headers.joined(separator:"\r\n")+"\r\n\r\n"+page).utf8)
    }
}

struct RequestLimit {
    private var seen=[Int:(time:Double,track:String)]()
    private var arrivals=[Double]()
    mutating func admit(_ sender:Int,_ track:String,at now:Double)->Bool {
        arrivals.removeAll{now-$0>=60}
        if let item=seen[sender], now-item.time < (item.track==track ? 180:30) {return false}
        guard arrivals.count<60 else{return false}
        seen=seen.filter{now-$0.value.time<180}
        seen[sender]=(now,track)
        arrivals.append(now)
        return true
    }
}

final class RequestRoom {
    private var listener:NWListener?
    private var clients=[ObjectIdentifier:NWConnection]()
    private var limiter=RequestLimit()
    private var expires:DispatchWorkItem?
    var onLink:((String?,String)->Void)?
    var onRequest:((RequestedTrack)->Bool)?
    var allowed:((RequestedTrack)->Bool)?
    static func isPrivate(_ address:String)->Bool {
        let octets=address.split(separator:".").compactMap{UInt8($0)}
        guard octets.count==4 else{return false}
        return octets[0]==10 || (octets[0]==172 && (16...31).contains(octets[1])) || (octets[0]==192 && octets[1]==168)
    }
    static func networks()->[String] {
        var first:UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first)==0 else{return []}
        defer {freeifaddrs(first)}
        var item=first,found=[String]()
        while let current=item?.pointee {
            item=current.ifa_next
            guard let addr=current.ifa_addr, Int32(addr.pointee.sa_family)==AF_INET,
                  String(cString:current.ifa_name).hasPrefix("en"),
                  current.ifa_flags & UInt32(IFF_UP) != 0 else{continue}
            var name=[CChar](repeating:0,count:Int(NI_MAXHOST))
            guard getnameinfo(addr,socklen_t(addr.pointee.sa_len),&name,socklen_t(name.count),nil,0,NI_NUMERICHOST)==0 else{continue}
            let ip=String(cString:name)
            if isPrivate(ip) {found.append(ip)}
        }
        return found
    }

    func stop(){
        expires?.cancel();expires=nil
        listener?.cancel();listener=nil
        for c in clients.values {c.cancel()}
        clients.removeAll()
        limiter=RequestLimit()
    }

    func start(_ ip:String){
        stop()
        // Loopback permits a test of the real listener with no network exposure.
        guard ip=="127.0.0.1" || Self.networks().contains(ip) else {
            onLink?(nil,"Connect to private Wi-Fi, then try again.");return
        }
        let params=NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(ip),port:.any)
        let path="/"+UUID().uuidString.lowercased()
        do {
            let server=try NWListener(using:params)
            listener=server
            server.stateUpdateHandler={ [weak self,weak server] state in
                guard let self,let server,server===self.listener else{return}
                switch state {
                case .ready:
                    guard let port=server.port else{return}
                    self.onLink?("http://\(ip):\(port)\(path)","Requests open for 3 hours")
                    let close=DispatchWorkItem{[weak self,weak server] in
                        guard let self,let server,server===self.listener else{return}
                        self.stop();self.onLink?(nil,"Session ended. Start again for a new code.")
                    }
                    self.expires=close;DispatchQueue.main.asyncAfter(deadline:.now()+10800,execute:close)
                case .failed,.waiting:
                    self.stop();self.onLink?(nil,"Check Wi-Fi and Local Network access.")
                default:break
                }
            }
            server.newConnectionHandler={ [weak self,weak server] c in
                guard let self,let server,server===self.listener,let port=server.port,self.clients.count<24,
                      case let .hostPort(remote,_)=c.endpoint,case let .ipv4(address)=remote,
                      (ip=="127.0.0.1" ? address == .loopback:Self.isPrivate(address.debugDescription.components(separatedBy:"%")[0])) else {c.cancel();return}
                let id=ObjectIdentifier(c)
                self.clients[id]=c
                c.start(queue:.main)
                self.read(c,host:"\(ip):\(port)",path:path,source:address.rawValue.hashValue,buffer:Data())
                DispatchQueue.main.asyncAfter(deadline:.now()+6){[weak self,weak c] in
                    if let c {self?.finish(c)}
                }
            }
            server.start(queue:.main)
        }catch{onLink?(nil,"Couldn’t open a local port. Try again.")}
    }
    private func finish(_ c:NWConnection){
        clients.removeValue(forKey:ObjectIdentifier(c))
        c.cancel()
    }
    private func read(_ c:NWConnection,host:String,path:String,source:Int,buffer:Data){
        c.receive(minimumIncompleteLength:1,maximumLength:4096){[weak self,weak c] data,_,done,error in
            guard let self,let c,self.clients[ObjectIdentifier(c)]===c else{return}
            guard let data,!data.isEmpty,error==nil else{self.finish(c);return}
            let bytes=buffer+data
            func send(_ code:Int,_ page:String){
                c.send(content:RequestHTTP.response(code,page),completion:.contentProcessed{[weak self,weak c] _ in
                    if let c {self?.finish(c)}
                })
            }
            switch RequestHTTP.parse(bytes,host:host,path:path){
            case .incomplete:if done {self.finish(c)} else {self.read(c,host:host,path:path,source:source,buffer:bytes)}
            case .invalid:send(404,"Request session unavailable.")
            case .valid(let http):
                if http.method=="GET" {send(200,GuestPage.form);return}
                guard let item=http.request else {send(400,GuestPage.notice("Check the title","Add a song name and keep each field under 97 characters."));return}
                guard self.limiter.admit(source,item.key,at:ProcessInfo.processInfo.systemUptime) else {
                    send(429,GuestPage.notice("Give it a minute","Leave room for the next person. Please don’t resend the same song."));return
                }
                if self.allowed?(item)==false {
                    send(400,GuestPage.notice("Choose a different track","This song is unavailable for this set."));return
                }
                guard self.onRequest?(item)==true else {send(503,GuestPage.notice("The list is full","Try again after the DJ clears a few requests."));return}
                send(200,GuestPage.notice("Request sent","The DJ will choose what fits the set. Enjoy the music."))
            }
        }
    }
}
