import Foundation

/// Fast, deterministic checks of the shipping code. No app delegate,
/// devices, deck instances, library scans, sample buffers or GPU work.
enum PlanningCheck {
    private struct Side:ScoredSide {
        let known=true,beat=0.5,grid=0.0,length=120.0,frames=0
        var speed=1.0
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
            for speed in [0.65,1,1.25,1.75] {
                let live=AudibleClock.elapsed(2,age:0.01,latency:0.08,rate:speed)
                let early=AudibleClock.elapsed(2,age:-0.01,latency:0.08,rate:speed)
                try expect(abs(live-2+0.07*speed)<0.000001,"presentation lag at deck speed")
                try expect(abs(early-2+0.09*speed)<0.000001,"future audio buffer")
                try expect(AudibleClock.elapsed(0.01,age:-0.02,latency:0.1,rate:speed)==0,"no early pad strike")
            }
            try expect(AudibleClock.elapsed(1,age:0.3,latency:0,rate:1)==1,"stale audio clock")
            try expect(AudibleClock.elapsed(.nan,age:0,latency:0,rate:1)==0,"bad clock")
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
            let sheet=LyricClock(0.19)
            guard let fitted=sheet.stretching(at:128,by:0.6,around:8) else{throw Failure(why:"pin")}
            try expect(abs(fitted.time(8)-8.19)<0.000001,"keep the first phrase")
            try expect(abs(fitted.time(128)-128.79)<0.000001,"move the later phrase")
            try expect(abs(fitted.time(68)-68.49)<0.000001,"interpolate the verse")
            try expect(fitted.stretching(at:15,by:0.01,around:8)==nil,"no drift from adjacent lines")
            try expect(fitted.stretching(at:128,by:82,around:8)?.drift==0.05,"bound clock slope")
            try expect(fitted.relative(to:fitted) == .flat,"no shift after install")
            let edited=fitted.rows(rows,duration:11)
            try expect(edited.count==2 && edited[1].words[0].line==1 && edited[1].end==11,"clip at end, retain line")
            try expect(LyricClock(-20).rows(rows,duration:11).isEmpty,"omit empty caption")
            let adjusted=fitted.apply(words,duration:20)
            for t in [0.0,8.002,8.6,8.93,10.50,10.55,128.0,184.26] {
                let actual=fitted.time(t),live=fitted.relative(to:sheet)
                try expect(abs(live.time(sheet.time(t))-actual)<0.000001,"pending drag over cached words")
                try expect(abs(live.raw(actual)-sheet.time(t))<0.000001,"pending projection inverse")
                let key=WordTimeline(adjusted).cursor(adjusted,at:actual)
                try expect(key.active==clock.cursor(words,at:t).active,"word alignment across drift")
            }
            for rate in [0.73,1,1.21] {
                var slide=LyricSlide(0,"a",40,sheet.offset,rate,reset:false,pivot:8,point:128)
                slide.move(40+0.6*155/rate)
                try expect(slide.timing==fitted,"gesture independent of deck rate")
                slide.move(40)
                try expect(slide.timing==sheet,"no cumulative drift")
            }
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
            for k in [0,1,2,10,11,12,13,14,15] {
                guard let move=DeskTiming(k,measured,measured,start:10,pivot:30.04,synchronized:true)
                    else{throw Failure(why:"desk timing")}
                let pickup=Double(DeskTiming.lead(k))*0.5
                let pivot=pickup>0 ? 30.0:30.04
                try expect(abs(move.entry+pickup-pivot)<0.00001 && abs(move.pivot-pivot)<0.00001,"desk pre-roll")
                try expect(abs((move.end-10)-move.duration)<0.00001 && abs((move.until-move.entry)-move.duration)<0.00001,"two clocks")
                try expect(move.fits(measured,measured,style:k),"same placement")
                try expect(!move.fits(Side(position:10.02,map:metrics),measured,style:k),"passed placement")
                let left=VocalPhrases(measured,[word("held",move.release-0.12,move.release+0.15,1)])
                let right=VocalPhrases(measured,[word("reply",move.entrance-0.09,move.entrance+0.16,2)])
                let open=VocalPhrases(measured,[])
                let crowded=move.inspect(left,right)
                try expect(crowded.clippedA && crowded.clippedB && !crowded.clean,"voice timing on both sides")
                try expect(move.inspect(open,open).clean,"no false collision")
                let manual=DeskTiming(k,measured,Side(position:4.183,map:metrics),start:10,pivot:30,synchronized:true,manual:true)
                try expect(manual?.entry==4.183,"manual cue exact")
                try expect(DeskTiming(k,measured,measured,start:119.999,pivot:10,synchronized:true)==nil,"end of A")
                try expect(DeskTiming(k,measured,measured,start:1,pivot:121,synchronized:true)==nil,"end of B")
            }
            if let blend=DeskTiming(0,measured,measured,start:10,pivot:30,synchronized:true) {
                let a=VocalPhrases(measured,[word("one",10.01,10.21),word("two",11.5,12.6)])
                let b=VocalPhrases(measured,[word("back",28.01,28.21)])
                try expect(blend.inspect(a,b).clash<0.01,"closed receiver")
                let both=VocalPhrases(measured,[word("overlap",29.51,30.49)])
                try expect(blend.inspect(a,both).clash>0.5,"overlapping singers")
                var slower=measured
                slower.speed=0.99
                try expect(!blend.fits(measured,slower,style:0),"changed pitch fader")
                try expect(!blend.fits(measured,measured,style:14),"changed style")
                let echo=DeskTiming(1,slower,measured,start:10,pivot:21,synchronized:true)
                try expect(echo?.synced==false && abs((echo?.until ?? 0)-21-1/0.99)<0.00001,"native receiver tempo")
            }else{throw Failure(why:"desk blend")}
            // A complete syllable, a later ad-lib, and the receiving singer.
            // All values below are fictional times in source seconds.
            let last=VocalPhrases(measured,[word("last",9.68,9.91,0),word("new",10.25,11,1)])
            guard let tail=WordEcho.Tail.read(last,at:10) else{throw Failure(why:"no tail")}
            try expect(tail.release>tail.stop && tail.release<10,"dry word first")
            let interrupted=VocalPhrases(measured,[word("late",9.65,10.16,0),word("tag",9.78,9.90,1)])
            try expect(WordEcho.Tail.read(interrupted,at:10)==nil,"no ad-lib over long note")
            let splitLine=VocalPhrases(measured,[word("start",9.70,9.90,2),word("end",10.25,10.75,2)])
            try expect(WordEcho.Tail.read(splitLine,at:10)==nil,"no unfinished line")
            let openB=VocalPhrases(measured,[word("arrival",22,22.8,1)])
            func pattern(_ b:VocalPhrases,rate:Double=1)->[Double]? {
                WordEcho.pattern(tail,rateA:1,guide:b,hit:20,rateB:rate)
            }
            try expect(pattern(openB)==[0.5,1.5,2.5],"offbeat delays")
            let firstPickup=VocalPhrases(measured,[word("pickup",20.19,20.36,1)])
            try expect(pattern(firstPickup)==[1,2,3],"delay around a pickup")
            let busy=VocalPhrases(measured,[word("vocal",20.1,21.55,1)])
            try expect(pattern(busy)==nil && pattern(openB,rate:2)==nil,"no space for replies")
            try expect(pattern(VocalPhrases(measured,[]))==nil,"need vocal evidence")
            let late=VocalPhrases(measured,[word("next",21.2,21.8,1)])
            try expect(pattern(late)==[0.5,1.5],"drop the final repeat")
            try expect(WordEcho.edge(0,duration:tail.length)==0 && WordEcho.edge(tail.length,duration:tail.length)==0,"smooth sample edges")
            try expect(WordEcho.edge(0.05,duration:tail.length)==1 && WordEcho.gain(0)>WordEcho.gain(1) &&
                       WordEcho.gain(1)>WordEcho.gain(2),"decaying replies")
            let throwTest=WordEcho(tail:tail,hit:20,taps:[0.5,1.5,2.5])
            let serialized=try JSONEncoder().encode(throwTest)
            let replayed=try JSONDecoder().decode(WordEcho.self,from:serialized)
            func fitsSet(_ score:WordEcho,exit:Double=10,entry:Double=20,rateB:Double=1.1,until:Double=45)->Bool {
                score.matches(exit:exit,entry:entry,beatA:0.5,beatB:0.5,rateA:1,rateB:rateB,until:until)
            }
            try expect(replayed==throwTest && fitsSet(replayed),"save echo timings")
            try expect(!fitsSet(replayed,exit:10.1) && !fitsSet(replayed,entry:20.1),"reject stale set cues")
            try expect(!fitsSet(replayed,rateB:2) && !fitsSet(replayed,until:21.5),"reject overlapping or truncated echoes")
            for taps in [[],[0.5],[0.5,1.25],[0.5,1.5,2.5,3.5],[0.0,1.0],[1.0,1.5],[1.0,2.0,Double.nan]] {
                try expect(!fitsSet(WordEcho(tail:tail,hit:20,taps:taps)),"reject malformed echo timing")
            }
            try expect(fitsSet(WordEcho(tail:tail,hit:20,taps:[1,2])),"allow two on-beat replies")
            let spare=VocalPhrases(measured,[word("last",9.18,9.41,0),word("new",10.3,11,1)])
            guard let call=WordEcho.Tail.read(spare,at:10),call.pickup==9.5 else{throw Failure(why:"pickup window")}
            let early=WordEcho(tail:call,hit:20,taps:[0.5,1.5])
            try expect(fitsSet(early) && early.level(-1)>early.level(0) && early.level(0)>early.level(1),"two-tempo delay decay")
            try expect(early.pickup(at:9.55)?.onSource==true && early.pickup(at:9.8)==nil,"pickup ends before kick")
            try expect(early.reply(at:20.25,beat:0.5,rateA:1,rateB:1)?.onSource==false,"delay on B")
            func echoStep(_ since:Double)->String {
                early.step(elapsed:4.4+since,landing:4.4,beatA:0.5,beatB:0.44,rateA:1,rateB:1.1)
            }
            try expect(echoStep(-0.53)=="A · Pickup" && echoStep(-0.7)=="A · Last word","old clock pickup")
            try expect(echoStep(0.21)=="B · Downbeat" && echoStep(0.23)=="B · Reply 1 / 2","new clock reply")
            try expect(echoStep(0.70)=="B · Reply 2 / 2" && echoStep(0.93)=="B · Release","finished echoes")
            let crowded=VocalPhrases(measured,[word("last",9.18,9.41,0),word("crowd",9.65,10.07,1)])
            try expect(WordEcho.Tail.read(crowded,at:10)==nil,"block a pickup over another voice")
            var corrupt=early.tail
            corrupt.pickup=9.65
            try expect(!fitsSet(WordEcho(tail:corrupt,hit:20,taps:early.taps)),"reject off-grid pickup")
            let oldRows=Caption.group([word("tail",9.68,9.91,0)])
            let nextRows=Caption.group([word("back",20.6,20.68,0)])
            func response(_ t:Double)->WordEcho.Reply? {throwTest.reply(at:t,beat:0.5,rateA:1,rateB:1.1)}
            guard let heard=response(20.26),
                  let printed=heard.line(oldRows,over:nextRows,at:20.26) else{throw Failure(why:"echo caption")}
            try expect(abs(printed.end-21.503)<0.00001 && printed.start==20.25,"echo length follows two clocks")
            try expect(response(20.2499)==nil && response(21.504)==nil,"no premature or stale echo")
            try expect(response(20.63)?.line(oldRows,over:nextRows,at:20.63)==nil,"incoming lead gets priority")
            try expect(heard.line(oldRows,over:nextRows,at:20.26,sheetTime:20.63)==nil,"drag gives singer priority")
            try expect(heard.line(nil,over:nextRows,at:20.26)==nil,"respect hidden lyrics")
            try expect(heard.line(rows,over:nil,at:20.26)==nil,"reject unrelated last word")
            try expect(LEDPhrase.read([printed],at:20.3,tunak:false)?.words==["tail"],"LED shows only sampled word")
            try expect((response(20.76)?.accent ?? 1)<heard.accent,"no full screen pulsing")
            var ticks=MixMark(start:20,stop:20,accent:20,armed:true)
            ticks.pattern = .answers(throwTest,0.5,1.1)
            var strikes=[Double](),gates=[Double]()
            ticks.gates{at,length,_ in strikes.append(at);gates.append(length)}
            try expect(strikes==[20.25,20.75,21.25] && abs(gates.last!+strikes.last!-printed.end)<0.00001,"echo marks match projected tail")
            ticks.pattern = .pads([.init(at:0.75,pad:3,gate:0.375,velocity:1)],0.48)
            var padGate=false
            ticks.gates{at,length,pad in padGate=pad==3 && abs(at-20.36)<0.00001 && abs(length-0.18)<0.00001}
            try expect(padGate,"preserve pad rests, accents and gate length")
            for style in [3,4,5,6,7,8,17,18,20,21,22,23,24,26,27] {
                let bars=editBars(style)
                guard let plan=EditTiming(style,measured,measured,start:12,hit:32,bars:bars,shift:0)
                    else{throw Failure(why:"edit timing")}
                let empty=VocalPhrases(measured,[])
                let badA=VocalPhrases(measured,[word("A",plan.release-0.25,plan.release+0.22,5)])
                let badB=VocalPhrases(measured,[word("B",plan.entrance-0.25,plan.entrance+0.22,6)])
                try expect(plan.clear(empty,empty) && !plan.clear(badA,empty) && !plan.clear(empty,badB),"protect both ends")
                try expect(!plan.fits(measured,measured,style:style,shift:1),"reject key change")
                try expect(!plan.fits(Side(position:12,map:metrics),measured,style:style,shift:0),"reject stale window")
                let lead=longOverlap(style) ? Double(bars*4)*measured.beat:0
                try expect(plan.entry==32-lead,"preserve lead-in")
            }
            try expect(EditTiming(36,measured,measured,start:10,hit:32,bars:4,shift:0)==nil,"never invent a riff")
            try expect(EditTiming(16,measured,measured,start:10,hit:32,bars:8,shift:0)==nil,"never invent a bass loop")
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
            guard let move=DeskTiming(0,measured,measured,start:29,pivot:20,synchronized:true),
                  let quick=AutoWindow(.fast,entry:0,side:measured,ideal:94),
                  let steady=AutoWindow(.medium,entry:0,side:measured,ideal:94) else{throw Failure(why:"pace setup")}
            let timed=PickCue(from:"a",to:one.key,at:24,style:0,tempo:1,grid:0,shift:0,locked:true,desk:move)
            let option=Pick(track:one,style:0,why:"timed",score:5.8,link:nil,cue:timed)
            try expect(option.displayTime(beat:0.5)==29 && timed.arrives==33,"show first sound, score completed exchange")
            try expect(option.available(at:27,beat:0.5) && !option.available(at:28.36,beat:0.5),"reserve scheduling lead")
            try expect(QueuedMix.timing(1.651,pinned:true) == .wait,"do not schedule too early")
            try expect(QueuedMix.timing(1.65,pinned:true) == .submit,"on-time scheduler")
            try expect(QueuedMix.timing(0.08,pinned:true) == .missed,"never improvise a missed ARM")
            try expect(QueuedMix.timing(-0.04,pinned:false) == .findNext,"late phrase fallback")
            try expect(QueuedMix.timing(.nan,pinned:false) == .missed,"no invalid host time")
            let aMark=MixMark(move,outgoing:true,armed:false),bMark=MixMark(move,outgoing:false,armed:true)
            try expect(aMark.label=="PLAN" && aMark.start==29 && aMark.stop==33 && aMark.accent==move.release,"source mark")
            try expect(bMark.label=="MIX" && bMark.start==18 && bMark.stop==22 && bMark.accent==move.entrance,"receiver mark")
            try expect(quick.score(timed,now:0) != nil && steady.score(timed,now:0)==nil,"pace by arrival")
            try expect(AutoWindow(.nearEnd,entry:0,side:measured,ideal:94)==nil,"outro search stays independent")
            try expect(quick.score(timed,now:27)==nil,"reserve load time")
            let protect=AutoWindow(.fast,entry:0,side:measured,ideal:94,drop:30)
            try expect(protect?.score(timed,now:0)==nil,"never shortcut through a drop")
            let run=AutoRun()
            let choices=[1:[longer,option,better]]
            try expect(run.best([longer],starred:[],recent:[],window:quick,alternatives:choices)?.style==0,"reuse fitting alternate")
            try expect(run.best([longer],starred:[],recent:[],window:steady,alternatives:choices)?.style==3,"keep original for rephrasing")
            try expect(run.best([longer],starred:[],recent:[],window:quick,alternatives:choices,now:29)==nil,"no stale options or off-page songs")
            let heldLine=VocalPhrases(measured,[word("held",6.8,9.5,3)])
            let clean=EntryHints().cleanEntrance(measured,heldLine,near:8,options:[],limit:20)
            try expect(!heldLine.canEnter(8) && clean.map{heldLine.canEnter($0)}==true,"avoid a mid-lyric entrance")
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
