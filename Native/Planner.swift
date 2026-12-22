import AppKit

// Compute a safe per-pair live automation envelope from four bars of local measurements.
struct DeskPlan {
    let fader:[Double], bassSwap:Double,midCut:Double,echo:Double
    func position(_ t:Double)->Double {
        let v=[0.0]+fader+[1.0],x=clamp(t)*4,i=min(3,Int(x))
        let f=x-Double(i)
        return v[i]+(v[i+1]-v[i])*f*f*(3-2*f)
    }
}
extension Booth {
    var intents:[String] {["Auto","Energy","Vocals","Surprise","Groove"]}
    var bankIndex:Int {MoveBank.index(style)}
    var bankRange:Range<Int> {MoveBank.banks[bankIndex].indices}
    var bankTitle:String {MoveBank.banks[bankIndex].title.uppercased()}
    func nextBank(){choose([10,16,20,26,32,3][bankIndex])}
    func deskPlan(_ i:Int,at move:DeskTiming?=nil)->DeskPlan {
        let a=decks[i],b=decks[1-i]
        let s=spectra[i].profile(move?.start ?? a.position,a.beat)
        let r=spectra[1-i].profile(move?.entry ?? b.position,b.beat)
        return DeskPlan.profile(s,r,direction:direction)
    }
    @objc func setIntent(_ item:NSMenuItem) {
        guard !isBusy,!performingSet else{return}
        direction=item.tag
        recommend()
        message="Local • "+rationale
    }
    func plannerMenu(){
        let m=NSMenu()
        m.addItem(withTitle:"On-device mix direction",action:nil,keyEquivalent:"")
        for (j,title) in intents.enumerated() {
            let v=m.addItem(withTitle:title,action:#selector(setIntent(_:)),keyEquivalent:"")
            v.tag=j;v.target=self;v.state=direction==j ? .on:.off
        }
        m.popUp(positioning:nil,at:NSPoint(x:650,y:40),in:self)
    }
}

extension DeskPlan {
    static func profile(_ s:[[Int]],_ r:[[Int]],direction:Int)->DeskPlan {
        func average(_ x:[[Int]],_ band:Int)->Double {Double(x.reduce(0){$0+$1[band]})/4000}
        let dense=clamp(min(average(s,1),average(r,1))*12)
        let lows=clamp((average(s,0)-average(r,0))*3,-0.15,0.15)
        let tilt=clamp((average(s,1)-average(r,1))*1.5,-0.12,0.12)
        let bias=direction==1 ? 0.07:direction==2 ? -0.08:0.0
        return DeskPlan(fader:[0.16+bias,0.5+bias+tilt,0.84+bias],
                        bassSwap:clamp(0.5+lows-bias,0.31,0.69),midCut:direction==2 ? 1:dense,
                        echo:direction==4 ? 0:direction==3 ? 0.54:0.12*(1-dense))
    }
}
