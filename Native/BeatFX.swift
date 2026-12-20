import Foundation
import Synchronization

/// Echo uses the existing post-EQ delay. The six additional sends live
/// at the original source rate, after stem selection and before pitch and
/// tempo. A gate can therefore stay on the kick as the deck speeds up.
enum BeatEffect:Int,CaseIterable {
    case echo,dub,jet,gate,pan,space,crush
    var name:String {["ECHO","DUB","JET","GATE","PAN","SPACE","CRUSH"][rawValue]}
    var description:String {
        ["Filtered echo","Stereo tape repeats","Swept flanger","Rhythmic gate",
         "Stereo autopan","Diffuse reverb","Bit and sample reduction"][rawValue]
    }
    var choices:[String] {
        switch self {
        case .echo,.dub:return ["1/4","1/2","3/4","1","3/2","2"]
        case .gate:return ["1/8","1/4","1/2","1","2"]
        case .jet,.pan:return ["1","2","4","8","16"]
        case .space:return ["ROOM","PLATE","HALL","ARENA"]
        case .crush:return ["12 BIT","8 BIT","6 BIT","4 BIT"]
        }
    }
    var initial:Int {[2,1,3,2,2,2,1][rawValue]}
    func beats(_ i:Int)->Double {
        switch self {
        case .echo,.dub:return [0.25,0.5,0.75,1,1.5,2][i]
        case .gate:return [0.125,0.25,0.5,1,2][i]
        case .jet,.pan:return [1,2,4,8,16][i]
        default:return 1
        }
    }
}

struct FXSelection:Equatable {
    var mode=BeatEffect.echo
    var division=BeatEffect.echo.initial
    var amount:Float=0
    var label:String {mode.choices[division]}
    func seconds(_ beat:Double)->Double {mode.beats(division)*beat}
    /// One release-store publishes all controls. Period in sixteenths of a
    /// sample bounds gate drift across a long song. Phase is a source offset.
    func packet(beat:Double,grid:Double)->UInt64 {
        guard mode != .echo,amount.isFinite,beat>0,beat.isFinite,grid.isFinite else{return 0}
        let period=clamp(seconds(beat)*44100,16,1048575)
        let period16=UInt64((period*16).rounded())
        let origin=UInt64(max(0,(grid*44100).truncatingRemainder(dividingBy:period)).rounded())
        let amount10=UInt64((clamp(Double(amount)/75)*1023).rounded())
        let id=UInt64(mode.rawValue | (division<<3))
        return id | (amount10<<6) | (period16<<16) | (origin<<40)
    }
}

private struct FXState {
    let id:UInt64,mode:BeatEffect,depth:Float,setting:Int,origin:Int
    let period:Double,tempo:Double,steps:Float,stride:Int,decay:Float
    init(_ code:UInt64){
        id=code & ~UInt64(0xffc0)
        mode=BeatEffect(rawValue:Int(code&7)) ?? .echo
        setting=Int((code>>3)&7)
        origin=Int(code>>40)
        depth=mode == .echo ? 0:Float((code>>6)&1023)/1023
        period=max(16,Double((code>>16)&0xffffff)/16)
        tempo=1/period
        switch setting {
        case 0:steps=2047;stride=2;decay=0.74
        case 1:steps=127;stride=4;decay=0.84
        case 2:steps=31;stride=7;decay=0.91
        default:steps=7;stride=12;decay=0.946
        }
    }
}

/// One producer (the audio callback) owns the complete delay history.
/// Switching types fades down to dry, resets the logical history without
/// clearing a large buffer, then brings in the next effect over 128 samples.
final class BeatFX:@unchecked Sendable {
    typealias LR=SIMD2<Float>
    private let parameters=Atomic<UInt64>(0)
    private let ring=UnsafeMutablePointer<LR>.allocate(capacity:131072)
    private let field=UnsafeMutablePointer<SIMD4<Float>>.allocate(capacity:4096)
    private var pos=0,last:UInt64=0,active=FXState(0),desired=FXState(0)
    private var depth:Float=0,delta:Float=0,fade=0
    private var memory=LR.zero,room=SIMD4<Float>.zero
    private var serial:UInt64=0

    init(){
        ring.initialize(repeating:.zero,count:131072)
        field.initialize(repeating:.zero,count:4096)
    }
    deinit {ring.deallocate();field.deallocate()}
    func publish(_ word:UInt64) {parameters.store(word,ordering:.releasing)}
    private func reset() {pos=0;memory = .zero;room = .zero}
    @inline(__always) private func fadeTo(_ goal:Float){
        delta=(goal-depth)/128
        fade=128
    }
    /// Called once per source block. Unit cost when off is one atomic load
    /// and one predictable branch. On seeks the source's edge ramp still runs.
    func begin(_ generation:UInt64)->Bool {
        let next=parameters.load(ordering:.acquiring)
        if serial != generation {
            serial=generation;last=next
            active=FXState(next);desired=active;depth=active.depth;fade=0
            reset()
        }else if next != last {
            last=next;desired=FXState(next)
            if active.id != desired.id && depth>0 {fadeTo(0)}
            else{
                if depth==0 || active.id != desired.id {reset()}
                active=desired
                fadeTo(desired.depth)
            }
        }
        return depth>0 || fade>0
    }

    @inline(__always) private func phase(_ frame:Int)->Double {
        let turns=Double(frame-active.origin)*active.tempo
        return turns-floor(turns)
    }
    @inline(__always) private func delayed(_ distance:Int)->LR {
        pos>=distance ? ring[(pos-distance)&131071]:.zero
    }
    @inline(__always) private func delay(_ distance:Double)->LR {
        let low=Int(distance)
        let a=delayed(low),b=delayed(low+1)
        return a+(b-a)*Float(distance-Double(low))
    }
    @inline(__always) private func diffuse(_ x:LR)->LR {
        // Four incommensurate delays with an orthogonal Householder feedback
        // matrix. Damping darkens each repeat without a hard high-frequency cut.
        var delayed=SIMD4<Float>.zero
        if pos>=1493 {delayed.x=field[(pos-1493)&4095].x}
        if pos>=1699 {delayed.y=field[(pos-1699)&4095].y}
        if pos>=2039 {delayed.z=field[(pos-2039)&4095].z}
        if pos>=2381 {delayed.w=field[(pos-2381)&4095].w}
        room+=(delayed-room)*0.34
        let sum=(room.x+room.y+room.z+room.w)*0.5
        let feedback=(room-SIMD4<Float>(repeating:sum))*active.decay
        let input=SIMD4(x.x,x.y,x.x*0.64+x.y*0.35,x.y*0.64-x.x*0.35)
        field[pos&4095]=input+feedback
        return LR(delayed.x+delayed.z*0.68,delayed.y-delayed.w*0.68)*0.62
    }
    @inline(__always) func process(_ x:LR,at frame:Int)->LR {
        if fade>0 {
            depth+=delta;fade-=1
            if fade==0 {
                if desired.id != active.id {
                    reset();depth=0;active=desired
                    if desired.depth>0 {fadeTo(desired.depth)}
                } else {depth=active.depth}
            }
        }
        guard depth>0 else{return x}
        let wet:LR
        switch active.mode {
        case .echo:return x
        case .dub:
            let tap=delay(min(active.period,131069))
            memory+=(tap-memory)*0.33
            let feedback=LR(memory.y,memory.x)*0.54
            // Opposite-channel returns, a little of the same side for
            // stereo records with hard-panned parts. Feedback is bounded.
            let v=x+feedback
            ring[pos&131071]=v/(LR(repeating:1)+v*v*0.07)
            wet=x*0.77+memory*0.68
        case .jet:
            let sweep=sin(phase(frame)*2*Double.pi)
            let flange=delay(132+107*sweep)
            ring[pos&131071]=x+flange*0.45
            wet=x*0.64+flange*0.52
        case .gate:
            let cycle=phase(frame),edge=min(0.17,180*active.tempo)
            // Fully open on each downbeat. Ease each edge over about 4 ms.
            let g=clamp(max((0.55-cycle)/edge,(cycle-1+edge)/edge))
            wet=x*Float(g*g*(3-2*g))
        case .pan:
            let pan=Float(sin(phase(frame)*2*Double.pi))*0.99
            wet=x*LR(sqrt(1-pan),sqrt(1+pan))
        case .space:
            let tail=diffuse(x)
            wet=x*0.59+tail*0.72
        case .crush:
            if pos % active.stride==0 {
                let scale=active.steps
                memory=LR((x.x*scale).rounded(),(x.y*scale).rounded())/scale
            }
            wet=memory
        }
        pos &+= 1
        let result=x+(wet-x)*depth
        if result.x.isFinite,result.y.isFinite {return result}
        reset();return .zero
    }
}
