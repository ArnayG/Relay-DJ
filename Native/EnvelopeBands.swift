import Foundation

/// One equal-power handoff per frequency band. Knobs act in *decibels*
/// after a deck fader. Subtracting half the knob travel on each side of
/// a blend therefore loses 13 dB right at the point of maximum overlap.
/// Compute the residual EQ needed after the fader instead. A band which
/// has already reached the other side can only get a small makeup boost.
struct EnvelopeBands {
    let out,into:Double

    init(position:Double) {
        let phase=clamp(position)*Double.pi/2
        out=cos(phase)
        into=sin(phase)
    }

    @inline(__always) private func travel(_ weight:Double,_ fade:Double,_ limit:Double,_ lift:Double)->Double {
        guard weight>0.0001 else{return -limit}
        let gain=20*log10(weight/max(0.68,fade))
        return gain<0 ? max(-limit,gain/26):min(lift,gain)/9
    }

    /// Fraction is the musical handoff of this band, independent of the
    /// physical fader. Limit is maximum cut in dial units, lift is in dB.
    func pair(_ fraction:Double,limit:Double=1,lift:Double=1.1)->(a:Double,b:Double) {
        let t=clamp(fraction)*Double.pi/2
        return (travel(cos(t),out,limit,lift),travel(sin(t),into,limit,lift))
    }

    /// Relative to each DJ's trim. Full travel must reach the stop, but
    /// preserve a user's cut on a band that only needs a makeup boost.
    static func turn(_ base:Double,_ change:Double)->Double {
        let offset=clamp(change,-1,1)
        if offset>0 && base<0 {return base+(1+base)*offset}
        return clamp(base*(1-abs(offset))+offset,-1,1)
    }
}
