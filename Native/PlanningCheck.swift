import Foundation

/// Fast, deterministic checks of the shipping code. No app delegate,
/// devices, deck instances, library scans, sample buffers or GPU work.
enum PlanningCheck {
    private struct Side:ScoredSide {
        let known=true,beat=0.5,grid=0.0,speed=1.0,length=120.0,frames=0
        var position=0.0,map:PhraseMap?
        let stem:VocalStem?=nil,bassMap:BassMap?=nil
    }
    private struct Failure:Error {let why:String}
    static func run()->Int32 {
        var checks=0
        func expect(_ condition:Bool,_ why:String)throws {
            guard condition else{throw Failure(why:why)}
            checks+=1
        }
        func word(_ s:String,_ a:Double,_ b:Double,_ line:Int?=nil)->Word {
            Word(word:s,start:a,end:b,confidence:0.95,line:line)
        }
        do {
            let side=Side()
            let words=[word("held",8,9.8,0),word("hey",8.5,8.7,0),
                       word("last",10.15,10.42,0),word("answer",10.52,10.84,1)]
            let clock=WordTimeline(words)
            try expect(clock.cursor(words,at:8.56).active==1,"answer on top")
            try expect(clock.cursor(words,at:8.7).active==0 && clock.cursor(words,at:8.7).next==2,"resume held word")
            try expect(clock.cursor(words,at:9.8).active==nil,"release at exact end")
            try expect(clock.cursor(words,at:7.99).active==nil,"rewind before opening")
            try expect(clock.cursor(words,at:10,since:9.5).active==0,"read past vocal activity")
            let guide=VocalPhrases(side,words)
            try expect(guide.active(9.1,9.3) && guide.seam(9.25).midLine,"held note under ad-lib")
            try expect(guide.seam(10).midLine,"within-line rest")
            try expect(!guide.seam(10.48).midLine,"line boundary")
            let release=guide.release(proposed:9,starts:9...12,after:0,playingFrom:8)
            try expect(release>10 && !guide.seam(release).midLine,"move past the vocal")
            let opening=guide.opening(9,offset:0,range:8...12)
            try expect(!guide.seam(opening).midLine,"incoming pickup")
            let rapid=VocalPhrases(side,[word("rapid",3.6,3.92),word("flow",4.06,4.23)])
            try expect(rapid.seam(4).midLine,"ASR breath")
            let rows=Caption.group(words)
            try expect(rows.count==2 && rows[0].end==10.42,"honour line IDs")
            try expect(Caption.group(Array(words.prefix(2))).first?.end==9.8,"held caption")
            try expect(Caption.current(rows,at:7.999)==nil,"no text before voice")
            for t in [10.519,10.52,10.60,10.41,10.53] {
                let next=t>=10.52
                try expect(Caption.current(rows,at:t)?.index==(next ? 1:0),"line on seek")
                let led=LEDPhrase.read(rows,at:t,tunak:false)
                let film=DakitiLettering.film(rows,at:t,tunak:false,seed:1)
                try expect(led?.words.last==(next ? "answer":"last"),"second screen line")
                try expect(film?.anchor==(next ? 10.52:8),"film line")
            }
            try expect(LEDPhrase.read(rows,at:11.2,tunak:false)==nil,"end of caption")
            let empty=HandoffForecast(side,[],enabled:false)
            try expect(empty.windows.isEmpty,"disabled forecast")
            var map=[[String:Double]]()
            for i in 0..<240 {
                let light=(48..<56).contains(i)
                map.append(["level":light ? 0.58:0.78,"bass":light ? 0.11:0.77,
                            "brightness":0.51,"attack":i%4==0 ? 0.8:0.3])
            }
            let data=try JSONSerialization.data(withJSONObject:["beat":0.5,"origin":0,"profile":map,"marks":[]])
            let metrics=try JSONDecoder().decode(PhraseMap.self,from:data)
            let measured=Side(map:metrics)
            let verse=[word("verse",10,23.9,0),word("bridge",28,39,1)]
            let ahead=HandoffForecast(measured,verse)
            let forecast=ahead.ranked(measured,words:[word("entry",4,5.6,0)],at:4).first
            try expect(forecast != nil && !ahead.windows.isEmpty,"musical windows")
            let seam=VocalPhrases(measured,verse)
            for item in ahead.windows {
                try expect(item.at>5 && !seam.seam(item.at+0.85).midLine,"no post-snap lyric cut")
            }
            let longVerse=HandoffForecast(measured,[word("solo",9,61,0)])
            try expect(!longVerse.windows.isEmpty && longVerse.windows.allSatisfy{$0.at>60 && $0.at<76},"wait beyond a long verse")
            try expect(ahead.windows.allSatisfy{$0.at<=60},"normal forecast limit")
            try expect(forecast?.reason=="Vocal gap for entry","reason uses actual entry")
            try expect(abs((forecast?.at ?? 0)+0.85-24)<0.02,"new kick fills the break")
            let link=Connection(word:"signal",outTime:16,inTime:5)
            let one=Track(title:"One",genre:"Artist one",bpm:120,file:nil,index:1)
            let two=Track(title:"Two",genre:"Artist two",bpm:120,file:nil,index:2)
            let intro=Pick(track:one,style:9,why:"reply",score:5,link:link)
            let cue=PickCue(from:"lead",to:"one",at:25,style:3,tempo:1,grid:0,shift:0,locked:true)
            let longer=Pick(track:one,style:3,why:"handoff",score:6,link:nil,cue:cue)
            let better=Pick(track:two,style:17,why:"hats",score:9,link:nil)
            let live=Booth.liveChoices([1:[intro,longer]],now:14,beat:0.5,holding:true)
            try expect(live[1]?.count==1 && live[1]?.first?.style==3,"expire one technique")
            try expect(Booth.liveChoices(live,now:25,beat:0.5,holding:false).isEmpty,"discard stale results")
            let auto=AutoRun()
            try expect(auto.best([longer,better],starred:[],recent:[])?.track.index==2,"fit outranks row")
            try expect(auto.best([longer,better],starred:[],recent:[17,17])?.track.index==1,"vary recent moves")
            auto.seen.insert(two.song.record)
            try expect(auto.best([longer,better],starred:[],recent:[])?.track.index==1,"no repeat")
            var catalog=[Int:[Pick]]()
            for n in 0..<25 {
                let track=Track(title:"Record "+String(n),genre:"Band "+String(n),bpm:120,file:nil,index:n+10)
                let main=Pick(track:track,style:18,why:"Main",score:9.5-Double(n)*0.01,link:nil)
                let alt=Pick(track:track,style:[3,5,6,14,17,22,27][n%7],why:"Alternate",score:8.7,link:nil)
                catalog[track.index]=[main,alt]
            }
            try auditPickPages(catalog,playing:one)
            var shelf=Shortlist()
            shelf.refresh(catalog,playing:one,starred:[])
            let firstPage=shelf.rows.map{$0.track.index}
            try expect(firstPage.count==12 && Set(firstPage).count==12 && shelf.more,"twelve distinct records")
            try expect(Set(shelf.rows.map(\.style)).count>=7,"diversify close alternatives")
            let revision=shelf.version
            shelf.refresh(catalog,playing:one,starred:[])
            try expect(shelf.version==revision && shelf.rows.map({$0.track.index})==firstPage,"same records stay under finger")
            catalog.removeValue(forKey:firstPage[3])
            shelf.refresh(catalog,playing:one,starred:[])
            try expect(shelf.rows.count==12 && shelf.version != revision,"replace expired slot")
            try expect(firstPage.indices.allSatisfy{$0==3 || shelf.rows[$0].track.index==firstPage[$0]},"only expired slot changes")
            // Motion decisions run entirely on coordinates. There is no
            // graphics device, texture, source footage or frame here.
            func hand(_ t:Float,_ x:Float,_ y:Float,_ other:Float?=nil,_ first:Float=0)->GestureSheet.Row {
                var p=GestureSheet.Row(repeating:0)
                p[0]=first+t;p[1]=first;p[2]=first+1;p[3]=1
                p[4]=x;p[5]=y;p[6]=0.55;p[7]=0.67
                p[8]=0.50;p[9]=0.53;p[10]=0.5;p[11]=0.4
                p[12]=other ?? p[8];p[13]=p[9];p[14]=0.20;p[15]=0.82
                return p
            }
            let times=(0...8).map{Float($0)/8}
            let rising=times.map{hand($0,0.54,0.72-0.37*$0)}
            let falling=times.map{hand($0,0.60,0.34+0.30*$0,nil,1.05)}
            let apart=times.map{hand($0,0.55+$0*0.10,0.48,0.45-$0*0.11,2.20)}
            let sweep=times.map{hand($0,0.36+$0*0.32,0.5,nil,3.40)}
            let gestures=GestureSheet(marks:rising+falling+apart+sweep,aspect:1.78)!
            let firstOnly=GestureSheet(marks:rising,aspect:1.78)!
            try expect(gestures.at(-1)==nil && gestures.at(1.025)==nil && gestures.at(4.41)==nil,"cut boundaries")
            try expect(gestures.at(0.96)==firstOnly.at(0.96),"tangent never crosses a shot")
            try expect(gestures.at(0.50)==rising[4],"preserve measured wrist")
            try expect(gestures.stroke(gestures.at(0.38)!) == .lift && gestures.stroke(falling[4]) == .fall,"motion chooses vertical motif")
            try expect(gestures.stroke(apart[4]) == .open && gestures.stroke(sweep[4]) == .sweep,"two hands and lateral sweeps")
            try expect(gestures.velocity(rising[4]).y<0 && gestures.velocity(falling[4]).y>0,"ink follows the wrist")
            let pan=times.map{ t -> GestureSheet.Row in
                var r=hand(t,0.50+0.18*t,0.51)
                r[8]+=0.18*t
                return r
            }
            let locked=GestureSheet(marks:pan,aspect:1.6)!
            try expect(abs(locked.velocity(pan[4]).x)<0.0001,"camera pan cannot launch particles")
            try expect(GestureSheet(marks:[rising[0],rising[5]],aspect:1.78)?.at(0.2)==nil,"no invented missing frames")
            try expect(GestureSheet(marks:[rising[2],rising[1]],aspect:1.78)==nil,"reject unsorted movement")
            // Sweep dial values only. Never instantiate or run an audio graph.
            var samples=0,largest=0.0
            for kind in [3,17,20,21,22,23,32,33,34,35] {
                for bars in kind==3 ? [4,8,16]:[editBars(kind)] {
                    let beats=Double(bars*4),steps=Int(beats*64)
                    var curve=ExchangeCurve(kind:kind,beats:beats)
                    curve.outgoing=SIMD4(0.11,-0.17,0.04,0.07)
                    curve.incoming=SIMD4(-0.08,0.04,-0.06,0.05)
                    var previous=curve.frame(0),maxJump=0.0,bounded=true,released=true
                    for step in 1...steps {
                        let f=curve.frame(Double(step)/Double(steps))
                        bounded = bounded && (0...1).contains(f.x)
                        for j in 0...3 {
                            bounded = bounded && (-1...1).contains(f.out[j]) && (-1...1).contains(f.into[j])
                            maxJump=max(maxJump,abs(f.out[j]-previous.out[j]),abs(f.into[j]-previous.into[j]))
                        }
                        if kind==3 && step>Int(0.88*Double(steps)) && f.x<0.999 {released=false}
                        previous=f;samples+=1
                    }
                    try expect(bounded,"dial range \(kind)")
                    try expect(previous.x>=0.999999,"finish fader \(kind)")
                    if kind==3 {
                        largest=max(largest,maxJump)
                        try expect(maxJump<0.09,"Bass Swap discontinuity \(maxJump)")
                        try expect(released,"close before unwind")
                        try expect(curve.frame(0.5).out.z < -0.96,"bass given to B")
                        let layers=curve.frame(0.34).pictureMix
                        try expect(layers.z>layers.x && layers.x<0.2,"hats arrive before bass")
                        try expect(curve.frame(0.5).pictureMix.x>0.94,"picture follows bass")
                        try expect(curve.frame(1).pictureMix == SIMD4<Float>(repeating:1),"picture lands on B")
                        for j in 0...3 {
                            try expect(abs(previous.out[j]-curve.outgoing[j])<0.00001 &&
                                       abs(previous.into[j]-curve.incoming[j])<0.00001,"restore manual trim")
                        }
                    }
                }
            }
            let relay=ExchangeCurve(kind:32,beats:32).frame(0.56).pictureMix
            let pickup=ExchangeCurve(kind:33,beats:32).frame(0.44).pictureMix
            try expect(relay.z>0.7 && relay.y<0.02,"film holds A's singer over new kit")
            try expect(pickup.y>0.95 && pickup.x<0.05,"film reveals B's singer before bass")
            print("Relay planning passed \(checks) checks over \(samples) mixer steps. Largest Bass Swap dial step",String(format:"%.4f",largest))
            return 0
        }catch {print("Planning check failed after \(checks) checks",error);return 1}
    }
}
