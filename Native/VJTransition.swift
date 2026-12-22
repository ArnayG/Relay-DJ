import AppKit

/// One held shot for a complete handoff, including the delay tail of a fast cut.
struct VJShot {
    let id:Double, kind:Int, to:Int, outgoing:Int, incoming:Int
    let seed:Double, beats:Double, end:Double
    var position:Double
    let tail:Double
    var pad=SIMD4<Float>.zero
    var bandMix=SIMD4<Float>.zero
    var manual:Bool {id == -1}
}

#if !WALL_CHECK
extension Stage {
    func handoff(_ b:Booth, _ original:Int, _ reduced:Bool) -> VJShot? {
        guard b.stageMix else {shot=nil;return nil}
        let now=b.clock
        var id=0.0,kind=0,to=1,p=0.0,beats=8.0,tail=0.0
        if let previewMix {
            kind=previewMix.kind; p=previewMix.progress
            beats=previewPair?.beats ?? 32
            id = -100-Double(kind)
        } else if let a=b.auto {
            id=a.at;kind=a.kind;to=a.to
            let d=b.decks[1-to], beat=d.beat/Double(d.speed.rate)
            beats=a.len/beat
            let latency=clamp(b.decks[to].player.outputPresentationLatency,0,1.5)
            if let e=b.decks[to].edit {
                beats=e.beats
                p=max(0,b.decks[to].renderPosition-latency*e.b.speed)/(e.beats*e.unit)
            } else if kind==1 || kind==2 {
                // The decks swap in 45 ms. Keep an echo afterimage for the tail.
                tail=kind==1 ? beat*1.55:0.18
                p=(now-a.at-latency)/tail
            } else {p=(now-a.at-latency)/a.len}
        } else if var s=shot,s.tail>0,now<s.end,abs(b.cross-Double(s.to))<0.03 {
            s.position=clamp(1-(s.end-now)/s.tail);shot=s;return s
        } else if b.decks.allSatisfy({$0.running}),b.cross>0.001,b.cross<0.999 {
            id = -1
            to=shot?.manual==true ? shot!.to:1-(previousProgram ?? b.programSide)
            p=abs(b.cross-Double(1-to))
        } else {shot=nil;return nil}
        if shot?.id != id {
            let a=b.decks[1-to],d=b.decks[to]
            var hash:UInt64=14695981039346656037
            let pair=a.track.title+" → "+d.track.title
            for byte in pair.utf8 {hash=(hash ^ UInt64(byte)) &* 1099511628211}
            let signature=Double(hash%100003)+floor(a.position/a.beat)*17+floor(d.position/d.beat)*31+Double(kind)*13
            let seed=abs(signature.truncatingRemainder(dividingBy:997))/997
            let head=d.edit?.hit ?? d.position
            let target=b.spectra[to].at(head)
            let before=b.spectra[to].at(max(0,head-4*d.beat))
            let choice=WallScenes.select(target,previousBass:before.z,seed:seed,excluding:original,move:kind,group:b.stageGroup)
            let dive=original == -5 && DakitiFootage.installed && d.track.song.record=="badshah|players"
                && videoCue(d.track).film == nil
                && (kind==3 || kind==23 || id == -1) && VideoCue.supports(b.stageGroup)
            let next=dive ? 33 : (VideoCue.supports(b.stageGroup) ? videoCue(d.track).scene(b.stageGroup,phrase:0,move:kind,excluding:original,ordinary:choice):choice)
            if previewMix==nil,p<=0,next<=(-5),next != original,b.stageScene==0,
               !b.audioWatch.pressure(now),b.projectionMode != .led {
                let lead=(b.exchange?.edit ?? d.edit)?.incoming(at:0) ?? d.held
                StageFilm.prepare(next,at:lead)
            }
            shot=VJShot(id:id,kind:kind,to:to,outgoing:original,incoming:next,
                        seed:seed,beats:beats,end:id+tail+(tail>0 ? clamp(d.player.outputPresentationLatency,0,1.5):0),position:0,tail:tail)
        }
        shot?.position=clamp(p)
        // Re-sample the immutable curve at the audible moment. No waiting
        // on the audio timer or transferring samples to the view.
        if previewMix==nil,let live=b.exchange,live.to==to,live.edit.kind==kind,!reduced {
            shot?.bandMix=live.curve.frame(clamp(p)).pictureMix
        }else{shot?.bandMix = .zero}
        if kind==PitchArrange.style,let score=(previewPair ?? b.decks[to].edit)?.pitchPerformance {
            shot?.pad=score.exposure(at:clamp(p)*beats)
        }
        return shot
    }
}
#endif

extension VJFrame {
    // Bound the highest-fill effects on Retina and 4K screens. Keep live
    // captions on the real surface.
    func single(_ scene:Int,_ draw:(CGContext,Int,Double)->Void) {
        let budget:Double
        switch scene {
        case 1:budget=960*540
        case 2,3,5,6,7,9,10,11,12,17,19,20,22,23,24:budget=1280*720
        default:draw(g,scene,0);return
        }
        boundedSurface(budget) {draw($0.g,scene,0)}
    }

    // Two live pictures and a moving mask are the peak rendering load.
    // This temporary image is released before the text pass starts.
    func composite(_ shot:VJShot,_ reduced:Bool,_ bands:SIMD3<Double>,_ fader:Double,
                   pinned:Int?=nil,_ draw:(CGContext,Int,Double)->Void) {
        let wall=WallScenes.wall
        let both=wall.contains(pinned ?? shot.incoming) && wall.contains(pinned ?? shot.outgoing)
        if shot.position<=0 || shot.position>=1 {
            let source=shot.position<=0 ? shot.outgoing:shot.incoming
            single(pinned ?? source) {target,_,_ in draw(target,source,0)}
            return
        }
        func render(_ frame:VJFrame) {
            frame.reveal(shot,reduced,bands,fader,pinned:pinned) {scene,offset in
                draw(frame.g,scene,offset)
            }
        }
        // A single high-fill background can cost more than two wall shots.
        // Keep one budget throughout a handoff so edges do not shimmer as
        // the mask opens. Live words are still drawn last at native scale.
        let a=pinned ?? shot.incoming,b=pinned ?? shot.outgoing
        func dense(_ scene:Int)->Bool {
            switch scene {
            case 2,3,5,6,7,9,10,11,15,17,19,20,22,23,24:return true
            default:return false
            }
        }
        let budget:Double
        if a==1 || b==1 {budget=896*504}
        else if both || (dense(a) && dense(b)) {budget=1024*576}
        else {budget=1280*720}
        boundedSurface(budget,render)
    }

    private func boundedSurface(_ budget:Double,_ render:(VJFrame)->Void) {
        let pixels=frameRect.applying(g.ctm)
        guard pixels.width*pixels.height>budget*1.2 else {render(self);return}
        let scale=sqrt(budget/(width*height))
        let w=max(1,Int((width*scale).rounded())),h=max(1,Int((height*scale).rounded()))
        let info=CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let layer=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:info) else {
            render(self)
            return
        }
        layer.translateBy(x:Double(w)/2,y:Double(h)/2)
        layer.scaleBy(x:Double(w)/width,y:Double(h)/height)
        layer.setFillColor(CGColor(gray:0,alpha:1))
        layer.fill(frameRect)
        // Some vector scenes still use AppKit paths for their ground and
        // discs. Their drawing must target the same bitmap as the CG mask.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(cgContext:layer,flipped:false)
        render(VJFrame(g:layer,width:width,height:height,t:t,pulse:pulse,low:low,mid:mid,high:high,cross:cross))
        NSGraphicsContext.restoreGraphicsState()
        guard let image=layer.makeImage() else {render(self);return}
        g.saveGState()
        g.interpolationQuality = .low
        g.draw(image,in:frameRect)
        g.restoreGState()
    }

    /// The source remains live behind a cutout of the incoming scene. A repeated
    /// pair has a stable motif but its shape follows the two performances.
    func reveal(_ shot:VJShot,_ reduced:Bool,_ bands:SIMD3<Double>,_ currentFader:Double,pinned:Int?=nil,
                _ draw:(Int,Double)->Void) {
        let p=shot.position,seed=shot.seed,k=shot.kind
        if p<=0 {draw(shot.outgoing,0);return}
        if p>=1 {draw(shot.incoming,0);return}
        if reduced {
            draw(shot.outgoing,0)
            g.saveGState();g.setAlpha(p);g.beginTransparencyLayer(auxiliaryInfo:nil)
            draw(shot.incoming,0)
            g.endTransparencyLayer();g.restoreGState()
            return
        }
        let kick=clamp(bands.z*4+low*0.6), snare=clamp(bands.y*4+mid*0.6)
        let air=clamp(bands.x*11+high*0.65)
        let phase=p*shot.beats, envelope=sin(pi*p)
        let direction=shot.to==1 ? 1.0 : -1.0
        let side=hypot(width,height)/2
        var path=CGMutablePath()
        func smooth(_ a:Double,_ b:Double)->Double {
            let x=clamp((p-a)/(b-a));return x*x*(3-2*x)
        }
        var cut=p, angle=(seed-0.5)*0.68
        var count=8+Int(14*seed), zoom=0.2
        let incomingID=pinned ?? shot.incoming, outgoingID=pinned ?? shot.outgoing
        let wallIndex=WallScenes.wall.firstIndex(of:incomingID)
        let light=wallIndex.map{color(WallScenes.tints[$0])} ??
            (shot.to==1 ? color(0xff8476):color(0x59eeff))
        let flash=0.6+0.35*sin(phase*2*pi)
        var radial=false, invert=false
        switch k {
        case 1: // Echo: travelling rings that eat the old picture in three repeats.
            radial=true;count=5;cut=pow(p,0.46);zoom=0.34
        case 2: // Blade wipe, narrow diagonal seam.
            cut=smooth(0,0.59);angle+=0.6;count=1;zoom=0.12
        case 3: // Bass swap: split from below; the bottom octave flips at beat 8.
            angle=pi*0.5;cut=0.27*p+0.47*smooth(0.475,0.525)+0.26*smooth(0.53,1);count=7
        case 4: // Trade 4s: opposing shutters answer in four- then two-beat blocks.
            cut=0.22*p+0.78*(smooth(0.30,0.35)-smooth(0.63,0.69)+smooth(0.81,0.85))
            count=4+Int(seed*5);angle=0
        case 5: // Roll: visible subdivisions double as the sample shrinks.
            count=4 << min(4,Int(p*4))
            cut=0.56*p+0.44*smooth(0.86,1);zoom=0.62
        case 6: // Fake drop: opening iris recoils and reopens at the real landing.
            radial=true;count=1
            cut=0.78*(smooth(0.22,0.32)-smooth(0.49,0.76))+smooth(0.91,1)
            zoom=0.48
        case 7: // Tape stop: collapsing old frame drags to a halt.
            invert=true;radial=true;count=1;cut=pow(p,2.7);zoom=0.08
        case 8: // Reverse: unwind the incoming spectrum from the edges.
            radial=true;invert=true;count=4+Int(seed*7);cut=smooth(0.35,1);zoom=0.52
        case 9: // Wordplay: reveal letter-height alternating bands at the rhyme.
            count=7;cut=0.17*p+0.83*smooth(0.74,1);angle=0;zoom=0.14
        case 10: // EQ relay: upper and lower banks react to separate bands.
            count=3;angle=0;cut=currentFader
        case 11: // Dub: delay ripples take over from a filtered centre.
            radial=true;count=8+Int(seed*8);cut=currentFader;zoom=0.39
        case 12: // Alternating crossfader pulses.
            count=8;cut=currentFader;angle+=0.23*sin(p*pi*8)
        case 13: // Mirror the live tease, pullback and release exactly.
            radial=true;count=1;cut=currentFader;zoom=0.55
        case 14: // Mid swap: open the vocal band first, then the outer bands.
            count=5;cut=currentFader;angle=0
        case 15: // Follow the filter as a moving aperture.
            radial=true;count=1;cut=0.35*p+0.65*currentFader;zoom=0.83
        case 16:
            count=4;angle=0.14*sin(phase*pi/2)*envelope
            if shot.beats>=31 {
                cut=0.24*p+0.12*smooth(0.25,0.28)+0.18*smooth(0.48,0.56)+0.46*smooth(0.735,0.79)
            } else {cut=0.42*p+0.23*smooth(0.23,0.28)+0.35*smooth(0.47,0.53)}
        case 17:
            count=34;angle=pi/2;cut=0.5*p+0.5*smooth(0.46,0.76);zoom=0.1
        case 18:
            radial=true;count=3;cut=0.33*p+0.67*smooth(0.72,1);zoom=0.38
        case 19:
            count=p<0.8125 ? 3:6;angle+=p*2*pi/3;cut=p+0.07*sin(p*24*pi)*sin(p*pi)
        case 20: // Two builds meet at the centre, the new kick opens the iris.
            radial=true;count=2;zoom=0.73
            cut=0.36*p+0.47*smooth(0.46,0.51)+0.17*smooth(0.52,0.80)
        case 21: // Keep the slats physically tied to the fader punches.
            count=6+2*Int(3*seed);angle=pi*0.25*direction
            cut=0.18*p+0.82*currentFader;zoom=0.24+0.30*snare
        case 22:
            radial=true;invert=true;count=1;zoom=0.62
            cut=0.24*smooth(0.08,0.47)+0.67*smooth(0.48,0.54)+0.09*p
        case 23:
            angle=0.5*pi;count=3;zoom=0.08;cut=0.62*currentFader+0.38*p
        case 24: // Reverse rotation follows the accelerating backspin.
            radial=true;invert=true;count=3;zoom=0.47;cut=smooth(0.54,1)
        case 25:
            let acceleration=p*p
            count=4+Int(12*acceleration);angle+=2*pi*acceleration
            cut=0.52*acceleration+0.48*smooth(0.84,1);zoom=0.52
        case 26:
            radial=true;count=6;cut=0.24*p+0.76*smooth(0.47,0.99)
            zoom=0.27+0.15*cos(phase*2*pi/0.75)
        case 27:
            count=p<0.5 ? 2:p<0.75 ? 8:12
            let subdiv=p<0.75 ? 2.0:3.0
            angle=0.21*sin(phase*pi*subdiv);cut=0.26*p+0.74*smooth(0.61,1)
        case 28:
            count=5;angle=0;cut=0.65*smooth(0.10,0.28)+0.35*smooth(0.74,1)
        case 29: // Show the incoming shot for both vocal teasers.
            let hook=smooth(0.24,0.26)-smooth(0.46,0.50)
            let reply=smooth(0.61,0.64)-smooth(0.72,0.77)
            count=3;angle=0.41;cut=0.63*hook+0.41*reply+smooth(0.82,1)
        case 30:
            radial=true;count=4;cut=0.34*smooth(0.2,0.76)+0.66*smooth(0.78,1)
            zoom=0.19+0.14*snare
        case 31:
            count=5;angle=0;cut=0.33*smooth(0.03,0.19)+0.67*smooth(0.43,0.69)
        case 32: // The new drum stripes lock together as the lead changes.
            count=4;angle=0.22*sin(phase*pi);cut=0.40*smooth(0,0.33)+0.60*smooth(0.42,0.83)
        case 33:
            radial=true;count=3;zoom=0.14+0.14*snare
            cut=0.36*smooth(0.23,0.39)+0.64*smooth(0.48,0.82)
        case 34:
            let response=smooth(0.33,0.38)-smooth(0.42,0.48)
            count=2;angle=pi/2;cut=0.20*p+0.43*response+0.80*smooth(0.47,0.84)
        case 35:
            count=p<0.37 ? 4:8;angle=pi/4
            cut=0.24*smooth(0,0.23)*(1-smooth(0.43,0.54))*(1+sin(phase*2*pi))+smooth(0.44,0.82)
        case 36: // The eight pitch pads open the stage in answering phrases.
            count=8;angle=pi/2
            let part=Double(shot.pad.w)
            cut=0.30*smooth(0.18,0.48)+0.22*part+0.48*smooth(0.65,1)
            zoom=0.045+0.025*Double(shot.pad.y)
        default: // Manual fader / blend: cross a continuous rippling front.
            count=1;zoom=0.11
        }
        if shot.bandMix.w>0 {
            let f=shot.bandMix
            let audible=0.42*Double(f.x)+0.38*Double(f.y)+0.20*Double(f.z)
            cut+=(audible-cut)*0.54*envelope
        }
        if cut>=1 {draw(shot.incoming,0);return}
        g.saveGState()
        if k==7 || k==8 {g.rotate(by:direction*envelope*(k==7 ? (2-p)*0.4 : -p*1.9))}
        if k==24 {g.rotate(by:-direction*pow(smooth(0.47,1),2)*pi*2.0)}
        draw(shot.outgoing,-envelope*zoom*0.3)
        g.restoreGState()
        let span=sin(clamp(cut)*pi)
        if cut<=0 {return}
        if radial && (incomingID==17 || outgoingID==17) && !invert {
            // Let the reveal pass through the same architecture as the portals.
            let dx=(seed-0.5)*width*0.23*span
            let dy=sin(phase*0.43)*height*0.067*span
            let targetW=width/2+abs(dx),targetH=height/2+abs(dy)
            func portal(_ q:Double) {
                let x=q*targetW,y=q*targetH
                path.addRect(CGRect(x:dx-x,y:dy-y,width:x*2,height:y*2))
            }
            for n in 0..<count {
                portal((Double(n)+cut)/Double(count))
                if n>0 {portal(Double(n)/Double(count))}
            }
        } else if radial {
            let dx=width*(seed-0.5)*0.35,dy=height*0.12*sin(seed*31)
            let extent=side+hypot(dx,dy)
            for n in 0..<count {
                let base=Double(n)/Double(count)
                let r=extent*(base+clamp(cut)/Double(count))
                let inner=extent*base
                for j in 0...100 {
                    let a=Double(j)*pi/50
                    let displacement=sin(a*(3+floor(seed*7))+phase*2)*air+cos(5*a+phase)*kick
                    let radius=r+span*displacement*min(39,extent/Double(count)*0.11)
                    let pt=CGPoint(x:dx+radius*cos(a),y:dy+radius*sin(a))
                    if j==0 {path.move(to:pt)}else{path.addLine(to:pt)}
                }
                path.closeSubpath()
                if n>0 {path.addEllipse(in:R(x:dx-inner,y:dy-inner,width:2*inner,height:2*inner))}
            }
            if invert {
                // Invert by reflecting the radius, preserving full coverage at the end.
                let outer=CGMutablePath()
                outer.addRect(frameRect)
                var tr=CGAffineTransform(translationX:dx,y:dy)
                let ratio=(1-cut)/max(cut,0.001)
                tr=tr.scaledBy(x:ratio,y:ratio).translatedBy(x:-dx,y:-dy)
                if count==1 {outer.addPath(path,transform:tr)}
                else {
                    for n in 0..<count {
                        let radius=extent*(Double(n)+1-cut)/Double(count)
                        outer.addEllipse(in:R(x:dx-radius,y:dy-radius,width:2*radius,height:2*radius))
                        if n>0 {
                            let r=extent*Double(n)/Double(count)
                            outer.addEllipse(in:R(x:dx-r,y:dy-r,width:2*r,height:2*r))
                        }
                    }
                }
                path=outer
            }
        } else {
            let transform=CGAffineTransform(rotationAngle:angle).scaledBy(x:direction,y:1)
            let extX=abs(cos(angle))*width/2+abs(sin(angle))*height/2
            let extY=abs(cos(angle))*height/2+abs(sin(angle))*width/2
            for n in 0..<count {
                let y0=extY*(Double(n)*2/Double(count)-1)
                let len=extY*2/Double(count)
                let direction=(n%2==0 || k==3 || k==10 || k==14) ? 1.0 : -1.0
                var band=air
                if k==10 || k==23 {band=[kick,snare,air][n]}
                if k==14 {band=n==2 ? snare+0.5:0}
                if k==28 || k==31 {band=n==2 ? (k==28 ? -1.8:1.8)*snare:kick}
                let shift=span*(sin(Double(n)*6.94+phase)*0.08+band*0.16)
                path.move(to:CGPoint(x:-direction*extX,y:y0),transform:transform)
                for j in 0...32 {
                    let y=y0+len*Double(j)/32
                    let wave=k==2 ? 0:sin(y*0.013+phase*0.8+seed*35)*(0.07+snare*0.065)
                    let x=extX*(2*clamp(cut+shift+wave*span)-1)*direction
                    path.addLine(to:CGPoint(x:x,y:y),transform:transform)
                }
                path.addLine(to:CGPoint(x:-direction*extX,y:y0+len),transform:transform);path.closeSubpath()
            }
        }
        g.saveGState();g.addPath(path);g.clip(using:.evenOdd)
        draw(shot.incoming,span*zoom*(0.8+0.2*kick))
        g.restoreGState()
        g.saveGState()
        g.setStrokeColor(light.withAlphaComponent(envelope*(0.34+flash*0.44)).cgColor)
        g.setLineWidth(1+air*1.7);g.addPath(path);g.strokePath()
        g.restoreGState()
    }
    private var frameRect:R {R(x:-width/2,y:-height/2,width:width,height:height)}
}
