import AppKit

/// A split key is one physical cap, with independent hit and press regions.
/// State lives in the legend and a light along the foot of the key. The
/// menu arrow carries no unrelated state and never shares space with a lamp.
enum BoothToolbar {
    static let screen=R(x:965,y:8,width:90,height:30)
    static let mode=R(x:1061,y:8,width:78,height:30)
    static let continuous=R(x:1145,y:8,width:148,height:30)
    static let bank=R(x:1299,y:8,width:92,height:30)
    static let screenSplit=64.0,paceSplit=75.0

    static func legend(_ s:String,_ r:R,lit:Bool,size:Double=12) {
        let ink=lit ? gold:white
        let font=NSFont(name:RelaySkin.face(s,size,mono:false,black:false),size:size) ?? .boldSystemFont(ofSize:size)
        let measured=(s as NSString).size(withAttributes:[.font:font]).width
        let fit=min(size,size*max(2,r.width-7)/max(1,ceil(measured)))
        label(s,r.offsetBy(dx:0,dy:-0.25),fit,ink)
        if lit {
            let w=min(32,r.width*0.50)
            box(R(x:r.midX-w/2,y:r.maxY-5.5,width:w,height:1.8),ink,0.9)
        }
    }
    static func divider(_ r:R,_ split:Double) {
        let x=r.minX+split
        line(x-0.5,r.minY+4,x-0.5,r.maxY-4,C.black.withAlphaComponent(0.75))
        line(x+0.5,r.minY+4,x+0.5,r.maxY-4,C.white.withAlphaComponent(0.15))
    }
    static func menu(_ s:String,_ r:R) {
        if !s.isEmpty {legend(s,R(x:r.minX+2,y:r.minY,width:r.width-16,height:r.height),lit:false,size:11.5)}
        let x=s.isEmpty ? r.midX:r.maxX-10
        let y=r.midY
        let path=NSBezierPath()
        path.move(to:.init(x:x-4,y:y-1.8))
        path.line(to:.init(x:x,y:y+1.8))
        path.line(to:.init(x:x+4,y:y-1.8))
        path.lineWidth=1.65;path.lineJoinStyle = .round;path.lineCapStyle = .round
        white.setStroke();path.stroke()
    }
}

extension Booth {
    private func splitKey(_ title:String,_ r:R,at split:Double,lit:Bool,detail:String,
                          press:@escaping ()->Void,menu:@escaping ()->Void) {
        let (left,right)=r.divided(atDistance:split,from:.minXEdge)
        keycap(r)
        pressFace(left){BoothToolbar.legend(title,left,lit:lit)}
        pressFace(right){BoothToolbar.menu(detail,right)}
        BoothToolbar.divider(r,split)
        hits.append((left,press))
        hits.append((right,{[unowned self] in
            defer {self.releaseFace()}
            menu()
        }))
    }

    private func modeKey(_ title:String,_ r:R,lit:Bool,_ action:@escaping ()->Void) {
        pressFace(r) {
            keycap(r,fill:lit ? color(0x28292b):nil)
            BoothToolbar.legend(title,r,lit:lit)
        }
        hits.append((r,action))
    }

    func performanceToolbar() {
        typealias Bar=BoothToolbar
        splitKey("VISUALS",Bar.screen,at:Bar.screenSplit,lit:stage?.isVisible==true,detail:"",
                 press:{[unowned self] in self.visuals()},menu:{[unowned self] in self.stageMenu()})
        if assist {
            modeKey("AI ASSIST",Bar.mode,lit:true){[unowned self] in self.setAssist()}
            splitKey("FULL AUTO",Bar.continuous,at:Bar.paceSplit,lit:fullAuto != nil,detail:autoPace.label.uppercased(),
                     press:{[unowned self] in self.toggleFullAuto()},menu:{[unowned self] in self.autoPaceMenu()})
            modeKey("X / "+bankTitle+"  ›",Bar.bank,lit:bankIndex>0){[unowned self] in self.nextBank()}
        } else {
            modeKey("MANUAL   /   M",R(x:Bar.mode.minX,y:8,width:161,height:30),lit:false){[unowned self] in self.setAssist()}
            for i in 0...1 {
                modeKey(i==0 ? "PFL A":"PFL B",R(x:1235+Double(i)*78,y:8,width:73,height:30),
                        lit:audition.monitoring===decks[i]){[unowned self] in self.cueChannel(i,canSelect:true)}
            }
        }
    }
}
