import AVFoundation
import Accelerate

/// Look ahead in an already printed clip. Use a single stereo gain so a
/// snare peak in one channel cannot bend the image or flatten its waveform.
/// The live master limiter still protects the complete output bus.
enum EnvelopeSafety {
    static func apply(_ clip:AVAudioPCMBuffer) {
        guard let pcm=clip.floatChannelData,clip.format.channelCount==2 else{return}
        let count=Int(clip.frameLength),block=96
        guard count>2*block else{return}
        let n=(count+block-1)/block
        var gains=[Float](repeating:1,count:n+1)
        let ceiling:Float=0.954
        var active=false
        // Both ends of each interpolation must be safe for the strongest
        // peak in the block. This holds even across a block boundary.
        for i in 0..<n {
            let at=i*block,len=vDSP_Length(min(block,count-at))
            var l:Float=0,r:Float=0
            vDSP_maxmgv(pcm[0]+at,1,&l,len)
            vDSP_maxmgv(pcm[1]+at,1,&r,len)
            let peak=max(l,r)
            if peak>ceiling {
                let goal=ceiling/peak
                gains[i]=min(gains[i],goal)
                gains[i+1]=goal
                active=true
            }
        }
        guard active else{return}
        let tick=Double(block)/clip.format.sampleRate
        let look=Float(exp(-tick/0.0022)),release=Float(exp(-tick/0.052))
        for i in stride(from:n-1,through:0,by:-1) {
            gains[i]=min(gains[i],1-(1-gains[i+1])*look)
        }
        for i in 1...n {
            gains[i]=min(gains[i],1-(1-gains[i-1])*release)
        }
        for i in 0..<n {
            if min(gains[i],gains[i+1])>=0.99999 {continue}
            let at=i*block,len=min(block,count-at)
            let from=gains[i],step=(gains[i+1]-from)/Float(len)
            for j in 0..<len {
                let k=at+j
                // Preserve both source joins sample for sample. Any peak
                // already on the source side belongs to the master bus.
                let edge=min(1,Float(min(k,count-k-1))/256)
                let gain=1+(from+step*Float(j)-1)*edge
                pcm[0][k]*=gain;pcm[1][k]*=gain
            }
        }
    }
}
