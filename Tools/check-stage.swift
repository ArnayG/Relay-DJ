// swiftc -module-cache-path .build/stage-test-modules -D STAGE_CHECK Native/Stage.swift Tools/check-stage.swift -o .build/check-stage
// .build/check-stage
// Uses only the Swift standard library. No window, engine or track files.
#if STAGE_CURVES
// The optional sweep compiles the production StemBlend declaration directly.
// Its inputs are fixed here so it needs no song analysis or audio engine.
import Foundation
struct StemPhrasing {
    var voiceTurn:Double
    var answer:Double
    var lateFill:Bool
    var routine:PairRoutine?
}
func clamp(_ value:Double,_ low:Double=0,_ high:Double=1)->Double {min(max(value,low),high)}
#endif

@main enum StageCheck {
    static func main(){
        typealias Feed=StageRouting.Feed
        var router=StageRouting()
        var checks=0
        func full(_ g:Double)->Feed {Feed(gain:g,lanes:SIMD4(repeating:1))}
        let off=full(0),all=full(1)
        let muted=Feed(gain:1,lanes:.zero)
        let acapella=Feed(gain:1,lanes:SIMD4(1,0,0,0))
        let instrumental=Feed(gain:1,lanes:SIMD4(0,1,1,1))
        let drums=Feed(gain:1,lanes:SIMD4(0,1,0,0))
        let bass=Feed(gain:1,lanes:SIMD4(0,0,1,0))
        let music=Feed(gain:0.03,lanes:SIMD4(0,0,0,1))
        func expect(_ a:Feed,_ b:Feed,_ clock:Int,_ singer:Int?,
                    _ exchange:(to:Int,progress:Double,kind:Int)?=nil,
                    playing:Bool=true,line:UInt=#line){
            // Deliberately different song clocks and grids.
            let seconds=[83.25,17.125]
            let cue=router.select(a,b,exchange:exchange){seconds[$0]}
            precondition(cue.i==clock && cue.now==seconds[clock],"wrong beat source",line:line)
            precondition(cue.vocal==singer && cue.vocalTime==seconds[singer ?? clock],"wrong lyric source",line:line)
            precondition(cue.playing==playing,"wrong transport state",line:line)
            checks+=1
        }
        // Manual no-voice, solo, fader mute and full pause.
        expect(all,off,0,0)
        expect(off,instrumental,1,nil)
        expect(muted,drums,1,nil)
        expect(bass,muted,0,nil)
        expect(off,music,1,nil)
        expect(off,acapella,1,1)
        expect(off,off,1,nil,playing:false)
        expect(full(0.019),muted,1,nil,playing:false)
        expect(acapella,instrumental,1,0)
        expect(instrumental,acapella,0,1)
        // Drum Relay shifts rhythm first. Hook Reveal shifts the vocal first.
        let harmonyAndVocal=Feed(gain:1,lanes:SIMD4(1,0,0,1))
        let kitAndBass=Feed(gain:1,lanes:SIMD4(0,1,1,0))
        expect(all,off,0,0)
        expect(harmonyAndVocal,kitAndBass,1,0,(1,0.61,32))
        expect(off,kitAndBass,1,nil)
        expect(off,all,1,1)
        expect(acapella,instrumental,1,0,(0,0.32,33))
        expect(acapella,music,1,0)
        // Shared backing during a mashup, then a fast manual takeover.
        expect(full(0.71),full(0.70),1,0)
        expect(full(0.69),full(0.71),1,0)
        expect(full(0.62),full(0.86),1,1)
        expect(full(0.93),full(0.57),0,0)
        // Conventional EQ timing, stacked lead, reversal and muted override.
        expect(all,all,0,0,(1,0.49,3))
        expect(all,all,1,1,(1,0.50,3))
        expect(all,all,1,0,(1,0.62,20))
        expect(all,all,1,0,(1,0.739,20))
        expect(all,all,1,1,(1,0.740,20))
        expect(all,all,0,1,(1,0.48,22))
        expect(all,all,1,0,(0,0.48,22))
        expect(all,all,1,1,(1,0.78,20))
        expect(all,all,0,1,(0,0.62,20))
        expect(instrumental,all,1,1,(1,0.62,20))
        expect(instrumental,instrumental,0,nil,(0,0.75,3))
        // A louder individual fill must not switch the whole picture.
        expect(harmonyAndVocal,kitAndBass,0,0,(1,0.41,34))
        expect(harmonyAndVocal,kitAndBass,0,0,(1,0.47,35))
        expect(harmonyAndVocal,kitAndBass,1,0,(1,0.51,35))
        expect(kitAndBass,harmonyAndVocal,0,1,(0,0.51,34))
        expect(off,all,1,1,(1,0.41,35))
        let preview=StageRouting.Cue.mapped(0,12.5)
        precondition(preview.playing && preview.vocal==0 && preview.vocalTime==12.5)
        let fx=StageRouting.Cue.mapped(1,3.2,suppress:true)
        precondition(fx.playing && fx.vocal==nil && fx.now==3.2)
        let bridge=StageRouting.Cue.mapped(1,7.75,bridge:true)
        precondition(bridge.bridge && bridge.vocal==1 && bridge.vocalTime==7.75)
        let paused=StageRouting.Cue.mapped(1,7.75,playing:false)
        precondition(!paused.playing && paused.vocal==nil)
        print("Stage routing passed \(checks+4) checks.")
#if STAGE_CURVES
        sweep()
#endif
    }

#if STAGE_CURVES
    static func sweep(){
        func check(_ kind:Int,_ length:Int,_ to:Int,_ ratio:Double,_ phrasing:StemPhrasing)->Int {
            let frames=length*32
            var route=StageRouting(),clock=1-to,voice=1-to
            var vocalChanges=0,clockChanges=0
            for frame in 0...frames {
                let p=Double(frame)/Double(frames)
                let v=StemBlend(kind,Double(length),p,phrasing)
                let left=ratio*v.gain*cos(v.x*Double.pi/2)
                let right=v.gain*sin(v.x*Double.pi/2)
                let a=StageRouting.Feed(gain:left,lanes:v.out)
                let b=StageRouting.Feed(gain:right,lanes:v.into)
                let cue=route.select(to==1 ? a:b,to==1 ? b:a,exchange:(to,p,kind)){$0==1 ? 19.4:84.7}
                let expected:Int?=left*v.out.x>=0.02 ? 1-to:right*v.into.x>=0.02 ? to:nil
                precondition(cue.playing && cue.vocal==expected,"silent frame or wrong caption deck")
                if let singer=cue.vocal {
                    precondition(cue.vocalTime==(singer==1 ? 19.4:84.7),"stale lyric clock")
                    if voice != singer {vocalChanges+=1;voice=singer}
                }
                if clock != cue.i {clockChanges+=1;clock=cue.i}
            }
            let reply=phrasing.routine.map{$0.pattern == .answer && $0.voice<0} ?? false
            precondition(vocalChanges==(reply ? 3:1),"lost call or response")
            precondition(clockChanges==1,"transient fill flipped the clock back")
            precondition(clock==to && voice==to,"failed to land on the incoming deck")
            return frames+1
        }
        var total=0
        for ratio in [0.40,0.69,0.9,1.0,1.1,1.5,2.5] {
            for kind in 32...35 {
                for length in [16,32,64] {
                    for to in 0...1 {
                        for offset in [-2.0,0,2] {
                            let turn:Double=kind==32 ? 4:kind==33 ? -4:0
                            let phrasing=StemPhrasing(voiceTurn:turn+offset,answer:offset<0 ? 4:2,lateFill:offset>0)
                            total+=check(kind,length,to,ratio,phrasing)
                        }
                    }
                }
            }
        }
        print("Stage passed \(total) stem curve frames.")
        var pairFrames=0,replies=0
        for move in PairRoutine.book {
            if move.pattern == .answer && move.voice<0 {replies+=1}
            for ratio in [0.70,1.0,1.5] {
                for to in 0...1 {
                    for offset in [-0.5,0,0.5] {
                        let phrasing=StemPhrasing(voiceTurn:move.voice+offset,answer:2,lateFill:false,routine:move)
                        pairFrames+=check(move.style,32,to,ratio,phrasing)
                    }
                }
            }
        }
        precondition(replies>0,"missing call and response coverage")
        print("Stage passed \(pairFrames) frames across \(PairRoutine.book.count) pair routines, including \(replies) with a vocal response.")
    }
#endif
}
