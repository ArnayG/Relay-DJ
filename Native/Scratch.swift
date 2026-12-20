import AVFoundation
import Synchronization
import os

/// An independent needle on the decoded stereo buffer. All public positions
/// are absolute source seconds. The normal transport can pause or keep slipping.
final class ScratchVoice {
    let node:AVAudioSourceNode
    private let renderer:ScratchRenderer

    init() {
        let render=ScratchRenderer()
        renderer=render
        let format=AVAudioFormat(standardFormatWithSampleRate:44100,channels:2)!
        node=AVAudioSourceNode(format:format) { silence,_,count,output in
            render.fill(silence,count,output)
        }
    }

    var volume:Float {
        get {node.volume}
        set {node.volume=newValue}
    }

    func begin(_ buffer:AVAudioPCMBuffer,at seconds:Double) {
        guard seconds.isFinite,buffer.frameLength>=2,buffer.format.sampleRate==44100,
              buffer.format.channelCount==2,!buffer.format.isInterleaved,
              let pointers=buffer.floatChannelData else {end();return}
        let maximum=Double(buffer.frameLength-1)
        let initial=min(maximum,max(0,seconds*44100))
        renderer.source.withLockUnchecked { state in
            // Only the control thread acquires or drops a reference to the PCM.
            state.buffer=buffer
            state.left=UnsafePointer(pointers[0])
            state.right=UnsafePointer(pointers[1])
            state.start=initial
            state.limit=maximum
            state.serial &+= 1
            renderer.target.store(initial,ordering:.relaxed)
        }
    }

    func move(to seconds:Double) {
        if seconds.isFinite {renderer.target.store(seconds*44100,ordering:.relaxed)}
    }

    func end() {
        renderer.source.withLockUnchecked { state in
            state.left=nil;state.right=nil
            state.buffer=nil
        }
    }
}

private final class ScratchRenderer:@unchecked Sendable {
    struct Source {
        var buffer:AVAudioPCMBuffer?
        var left:UnsafePointer<Float>?,right:UnsafePointer<Float>?
        var start=0.0,limit=0.0
        var serial:UInt64=0
    }
    let source=OSAllocatedUnfairLock(uncheckedState:Source())
    let target=Atomic<Double>(0)
    // All state below belongs solely to the source node's render thread.
    private var serial:UInt64=0
    private var position=0.0,speed=0.0,gain=0.0
    private var lastL:Float=0,lastR:Float=0
    private var tailL:Float=0,tailR:Float=0
    private var tailLength=0

    private func beginTail() {
        tailL=lastL;tailR=lastR
        tailLength=(lastL==0 && lastR==0) ? 0:128
    }

    @inline(__always) private func emit(_ x:Float,_ y:Float,_ i:Int,_ a:UnsafeMutablePointer<Float>,_ b:UnsafeMutablePointer<Float>) {
        if tailLength>0 {
            tailLength-=1
            let mix=Float(tailLength)/128
            lastL=x+(tailL-x)*mix;lastR=y+(tailR-y)*mix
        } else {
            lastL=x;lastR=y
        }
        a[i]=lastL;b[i]=lastR
    }

    func fill(_ silence:UnsafeMutablePointer<ObjCBool>,_ count:AVAudioFrameCount,
              _ output:UnsafeMutablePointer<AudioBufferList>)->OSStatus {
        let slots=UnsafeMutableAudioBufferListPointer(output)
        guard slots.count==2,let l=slots[0].mData,let r=slots[1].mData else{return kAudio_ParamError}
        let a=l.assumingMemoryBound(to:Float.self),b=r.assumingMemoryBound(to:Float.self)
        let n=Int(count)
        silence.pointee=false
        // No blocking, allocation, ARC ownership changes or UI calls in this path.
        let played=source.withLockIfAvailableUnchecked { state -> Bool in
            guard let left=state.left,let right=state.right else{return false}
            if state.serial != serial {
                beginTail()
                serial=state.serial;position=state.start;speed=0;gain=0
            }
            let desired=min(state.limit,max(0,target.load(ordering:.relaxed)))
            let limit=Int(state.limit)
            // A critically damped position servo smooths mouse packet boundaries.
            // The signed velocity directly controls pitch and playback direction.
            let k=1.0/365
            for i in 0..<n {
                speed+=k*(k*(desired-position)-2*speed)
                speed=min(6,max(-6,speed))
                let next=min(state.limit,max(0,position+speed))
                let magnitude=abs(next-position)
                let want=min(1,magnitude*10)
                gain+=0.018*(want-gain)
                // Integrate over the swept interval when the platter is moving
                // faster than nominal speed. Interpolate fractional source frames.
                let taps=max(1,Int(magnitude.rounded(.up)))
                let delta=(next-position)/Double(taps)
                var at=position+delta*0.5
                var x:Float=0,y:Float=0
                for _ in 0..<taps {
                    let index=min(limit-1,max(0,Int(at)))
                    let fraction=Float(at-Double(index))
                    x+=left[index]+fraction*(left[index+1]-left[index])
                    y+=right[index]+fraction*(right[index+1]-right[index])
                    at+=delta
                }
                let level=Float(gain)/Float(taps)
                emit(x*level,y*level,i,a,b)
                position=next
            }
            return true
        }
        if played != true {
            if tailLength==0 {beginTail()}
            if tailLength==0 {
                memset(l,0,n*MemoryLayout<Float>.stride)
                memset(r,0,n*MemoryLayout<Float>.stride)
                silence.pointee=true
            } else {
                for i in 0..<n {emit(0,0,i,a,b)}
            }
        }
        return noErr
    }
}
