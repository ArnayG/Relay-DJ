import AppKit
import AVFoundation
let app=NSApplication.shared
let booth=Booth()
booth.engine.mainMixerNode.outputVolume=0
booth.prepareMusic()
let timeout=booth.clock+18
while !booth.loading.isEmpty && booth.clock<timeout {RunLoop.current.run(until:Date().addingTimeInterval(0.025))}
let a=booth.decks[0],b=booth.decks[1]
func check(_ i:Int,_ kind:Int){
  let x=booth.decks[i],y=booth.decks[1-i]
  booth.cancel()
  x.seek(x.cue+32*x.beat,play:false)
  y.seek(y.cue+32*y.beat,play:false)
  booth.cross=Double(i);booth.levels()
  booth.toggle(i)
  RunLoop.current.run(until:Date().addingTimeInterval(0.45))
  let start=y.position,prior=y.speed.rate
  booth.choose(kind)
  booth.launch()
  precondition(booth.phaseLock != nil)
  RunLoop.current.run(until:Date().addingTimeInterval(0.2))
  booth.tick()
  booth.cancel()
  precondition(!y.running && y.speed.rate==prior && abs(y.position-start)<0.0001)
  booth.choose(kind)
  booth.launch()
  let at=booth.auto!.at
  print("Start",i,"kind",kind,"BPM",x.track.bpm,y.track.bpm,"wait",at-booth.clock)
  var j=0,updates=0,errs=[Double]()
  while booth.auto != nil && booth.clock<at+10 {
    if j==4 {RunLoop.current.run(until:Date().addingTimeInterval(0.23))}
    RunLoop.current.run(until:Date().addingTimeInterval(0.025));booth.tick()
    let now=mach_absolute_time()
    if let l=booth.phaseLock,let lead=x.beatAtHost(now),let follow=y.beatAtHost(now),booth.clock>=at {
       let elapsed=booth.clock-at
       let err=beatCorrection(follow,lead)*x.beat*1000/Double(x.speed.rate)
       if elapsed>0.4 {errs.append(abs(err))}
       if j%8==0 {print(String(format:"%+.3fs diff %+6.2fms rate %6.4f trim %6.4f filter %5.3f",elapsed,err,y.speed.rate,y.speed.phaseTrim,l.error))}
       updates=l.updates;j+=1
    }
  }
  print("Measured",errs.count,"updates",updates,"median",errs.isEmpty ? 999:errs.sorted()[errs.count/2],"max",errs.max() ?? 999)
  precondition(booth.phaseLock==nil && y.speed.phaseTrim==1)
  precondition(updates>0)
  print("Completion",booth.cross,y.running)
}
check(0,0)
check(1,10)
