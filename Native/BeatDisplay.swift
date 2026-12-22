import AppKit

extension Booth {
    // The overview above these lanes still owns track seeking. Both rulers
    // use wall seconds per pixel, so synced decks line up at different rates.
    func drawBeatDisplay(_ i:Int,at heard:Double,mark:MixMark?=nil) {
        let d=decks[i]
        guard let track=d.track,let context=NSGraphicsContext.current?.cgContext,
              heard.isFinite,d.duration>0 else{return}
        let lane=BeatLane(side:i,heard:heard,rate:Double(d.speed.effectiveRate),
                          duration:d.duration,context:context)
        context.saveGState()
        defer{context.restoreGState()}
        context.clip(to:R(x:0,y:lane.top,width:1400,height:50))
        lane.background()
        lane.waveform(d.peaks)
        if let start=d.loopStart {
            lane.loop(from:start,length:d.loopLength)
        }else if let passage=d.mixLoop,d.loopLit {
            lane.loop(from:passage.point,length:passage.period)
        }
        let map=track.analysis?.grid==d.grid && track.analysis?.bpm==track.bpm ? d.phrases:nil
        lane.ruler(origin:d.grid,beat:track.bpm>0 ? d.beat:0,pulses:map?.pulses)
        // The library applies the DJ's per-track lyric offset to transcripts.
        // Use every word, including short words excluded from Wordplay.
        if let words=displayWords(track.index),!words.isEmpty {
            lane.words(words,clock:pendingLyricClock(track),timeline:wordTimelines[track.index])
        }
        if let slide=lyricSlide,slide.side==i,slide.key==track.key {
            let badge=R(x:8,y:lane.lyricY,width:140,height:17)
            box(badge,colors[i])
            label(slide.badge,badge,12,bg)
        }
        if let mark {lane.handoff(mark)}
        if track.file != nil {
            let edited=track.analysis?.manualGrid==true
            button("GRID",R(x:4,y:lane.waveY-10,width:54,height:20),edited ? gold:colors[i],edited,11){[unowned self] in
                self.editGrid(i)
            }
        }
    }
}

private struct BeatLane {
    let side:Int,heard:Double,duration:Double,scale:Double
    let context:CGContext
    let tint:C,top:Double,waveY:Double,rulerY:Double,lyricY:Double
    private static let numbers=NSFont(name:"DINAlternate-Bold",size:12) ?? NSFont.monospacedDigitSystemFont(ofSize:11,weight:.bold)
    private static let lyrics=NSFont(name:"HelveticaNeue-Medium",size:13) ?? NSFont.systemFont(ofSize:13,weight:.medium)

    init(side:Int,heard:Double,rate:Double,duration:Double,context:CGContext) {
        self.side=side;self.heard=heard;self.duration=duration;self.context=context
        scale=LyricSlide.scale(rate)
        tint=colors[side];top=124+50*Double(side)
        // The two beat strips meet at the middle. Lyrics stay on the outer
        // edges even through long instrumental sections and loop releases.
        waveY=side==0 ? 152:196
        rulerY=side==0 ? 160:174
        lyricY=side==0 ? 124:207
    }
    private func x(_ seconds:Double)->Double {700+(seconds-heard)*scale}
    private func fill(_ left:Double,_ y:Double,_ width:Double,_ height:Double,_ c:C) {
        guard width>0,height>0 else{return}
        context.setFillColor(c.cgColor)
        context.fill(R(x:left,y:y,width:width,height:height))
    }
    func background() {
        fill(0,top,1400,50,bg)
        fill(0,waveY-12,1400,24,tint.withAlphaComponent(0.065))
        fill(0,waveY-0.5,1400,1,tint.withAlphaComponent(0.22))
    }
    func waveform(_ peaks:[Double]) {
        guard !peaks.isEmpty else{return}
        // Batched bars avoid allocating an NSBezierPath per sample. Take the
        // peak over the displayed time interval to retain short transients.
        let samples=Double(peaks.count)/duration
        let step=samples/scale
        let core=side==0 ? color(0xb2e5fa):color(0xffbdad)
        var outer=[R](),inner=[R]()
        outer.reserveCapacity(700);inner.reserveCapacity(700)
        for half in 0...1 {
            outer.removeAll(keepingCapacity:true);inner.removeAll(keepingCapacity:true)
            for column in (half*700)..<(half*700+700) {
                let index=heard*samples+Double(column-700)*step
                guard index>=0,index<Double(peaks.count) else{continue}
                let first=Int(index),last=min(peaks.count-1,Int(index+step))
                var peak=peaks[first]
                if last>first {for j in (first+1)...last {peak=max(peak,peaks[j])}}
                let height=min(11.5,22*peak+4*sqrt(max(0,peak)))
                let z=Double(column)
                outer.append(R(x:z,y:waveY-height,width:1,height:2*height))
                inner.append(R(x:z,y:waveY-0.36*height,width:1,height:0.72*height))
            }
            guard !outer.isEmpty else{continue}
            context.setFillColor(tint.withAlphaComponent(half==0 ? 0.54:0.96).cgColor)
            context.fill(outer)
            context.setFillColor(core.withAlphaComponent(half==0 ? 0.58:0.91).cgColor)
            context.fill(inner)
        }
    }
    func loop(from start:Double,length:Double) {
        // The heard playhead already wraps. Shade the captured region on
        // the real source timeline, including fractional-beat rolls.
        let left=x(start),right=x(start+length)
        let y=side==0 ? 142.0:188.0
        fill(left,y,right-left,18,gold.withAlphaComponent(0.11))
        fill(left,side==0 ? y:y+16,right-left,2,gold)
        for mark in [left,right] {fill(mark-1,y,2,18,gold)}
    }
    func ruler(origin:Double,beat:Double,pulses:[Double]?) {
        let lineY=side==0 ? 172.0:174.0
        let bodyY=side==0 ? 142.0:188.0
        fill(0,rulerY,1400,14,color(0x131518).withAlphaComponent(0.88))
        fill(0,lineY,1400,2,bg)
        guard beat.isFinite,beat>0,origin.isFinite else{
            text("FREE",4,rulerY-0.5,12,muted,43,.left,true)
            return
        }
        let index=(heard-origin)/beat
        let regular=beat*scale
        let first=max(0,Int(floor(index-700/regular))-1)
        let last=min(Int(floor((duration-origin)/beat)),Int(ceil(index+700/regular))+1)
        guard first<=last else{return}
        let times=RulerPulses(origin:origin,beat:beat,observed:pulses)
        let current=times.number(at:heard)
        let past=tint.withAlphaComponent(0.52)
        let tick=tint.withAlphaComponent(0.67),faint=tint.withAlphaComponent(0.30)
        var previousRight=current>=0 ? 61.0:0.0
        var position=times.time(first)
        for n in first...last {
            let mark=x(position)
            let next=times.time(n+1)
            let stride=(next-position)*scale
            position=next
            let strong=n%4==0
            let c=n<current ? past:tint
            if n==current {
                fill(mark,rulerY,stride,14,tint.withAlphaComponent(0.18))
                fill(mark,lineY,700-mark,2,tint)
            }
            fill(mark-0.5,bodyY,1,18,bg.withAlphaComponent(0.75))
            fill(mark+(strong ? -1:0),bodyY,strong ? 2:1,18,strong ? white.withAlphaComponent(0.82):tick)
            fill(mark,rulerY,strong ? 3:1.5,14,strong ? c:tick)
            if n<last {
                for subdivision in 1...3 {
                    let h=subdivision==2 ? 5.0:2.5
                    let y=side==0 ? lineY-h:lineY+2
                    fill(mark+stride*Double(subdivision)/4,y,1,h,faint)
                }
            }
            // A full bar.beat number on every downbeat, then the count
            // through 2, 3 and 4. Keep the first beat unmistakable.
            let name=strong ? "\(n/4+1).1":String(n%4+1)
            let width=min(stride-4,Double(name.count)*6+6)
            var left=mark+3
            // Protect the type from the playhead. Leave the timing tick in
            // place and keep a narrow clear strip on either side of x=700.
            if left<704 && left+width>696 {
                left=704+width+1<mark+stride ? 704:mark-width-3
            }
            guard left>previousRight+1,left+width<1400 else{continue}
            previousRight=left+width
            if strong {fill(left,rulerY,width,14,c)}
            let ink=strong ? bg:n==current ? white:n<current ? muted:c
            (name as NSString).draw(at:NSPoint(x:left+2,y:rulerY-0.6),
                                    withAttributes:[.font:Self.numbers,.foregroundColor:ink])
        }
        // The same compact readout remains legible while a scrolling beat
        // passes beneath the center needle.
        if current>=0 {
            fill(0,rulerY,61,14,bg)
            fill(0,rulerY,15,14,tint)
            text(side==0 ? "A":"B",0,rulerY-0.5,12,bg,15,.center,true)
            text("\(current/4+1).\(current%4+1)",18,rulerY-0.5,12,white,40,.center,true)
        }
    }
    func words(_ words:[Word],clock:LyricClock,timeline:WordTimeline?) {
        let heard=clock.raw(self.heard)
        fill(0,lyricY,1400,17,bg)
        // Locate the word at the engine's audible source position. Binary
        // search is independent of seeking, changing rate and looping back.
        let (low,active)=(timeline ?? WordTimeline(words)).cursor(words,at:heard)
        let pivot=active ?? low
        let timingY=side==0 ? 140.0:207.0
        let quiet=tint.withAlphaComponent(0.56)
        for direction in [1,-1] {
            var k=direction==1 ? pivot:pivot-1
            var edge=direction==1 ? 704.0:696.0
            while words.indices.contains(k) {
                let word=words[k],start=x(clock.time(word.start)),end=x(clock.time(word.end))
                guard start<1400,end>0 else{break}
                let singing=k==active
                // Only move the label to avoid crowding. The needle and
                // duration stroke always meet at the measured start and end.
                let ink=singing ? bg:direction<0 ? muted:white
                let attrs:[NSAttributedString.Key:Any]=[.font:Self.lyrics,.foregroundColor:ink]
                let token=word.word as NSString
                let width=ceil(token.size(withAttributes:attrs).width)+8
                let left=direction==1 ? max(start,edge):min(start,edge-width)
                guard left>=0,left+width<=1400 else{break}
                if singing {
                    fill(left,lyricY,width,17,tint)
                    let elapsed=clamp((heard-word.start)/max(0.001,word.end-word.start))
                    fill(left,lyricY,width*elapsed,17,white.withAlphaComponent(0.32))
                }
                token.draw(at:NSPoint(x:left+4,y:lyricY+0.2),withAttributes:attrs)
                fill(start,timingY,max(1,end-start-1),1,singing ? white:quiet)
                fill(start,side==0 ? timingY:timingY-2,1.5,3,singing ? white:tint)
                edge=direction==1 ? left+width+1:left-1
                // After a short answer ends, the longer word can become
                // active again. Keep the finished answer off the future lane.
                k=singing && direction==1 ? low:k+direction
            }
        }
    }
    func handoff(_ plan:MixMark) {
        let mark=x(plan.start),end=x(plan.stop),accent=x(plan.accent)
        let y=side==0 ? 142.0:188.0
        let ink=plan.armed ? gold:mint
        if end>0,mark<1400,end>mark+4 {
            let l=max(0,mark),r=min(end,1400)
            fill(l,y+16,max(0,r-l),2,ink.withAlphaComponent(0.7))
            if accent>mark+4 && accent<end-4 {fill(accent-1,y+10,2,8,white)}
            fill(end-1,y+11,2,7,ink)
        }
        plan.gates {time,duration,pad in
            let left=x(time),right=x(time+duration)
            guard left<1400,right>0 else{return}
            let v=y+12-Double(pad)*1.4
            let lit=time<=heard && heard<time+duration
            fill(left-1,v-1,max(3,right-left+1),5,bg)
            fill(left,v,max(2,right-left-1),3,lit ? white:ink)
        }
        guard (0...1400).contains(mark) else{return}
        fill(mark-1,y,2,18,ink)
        let flag=mark>1365 || (mark<700 && mark>664) ? mark-32:mark+1
        fill(flag,y+2,31,14,ink)
        if !plan.armed {fill(flag+1,y+3,29,12,bg)}
        text(plan.label,flag,y+1,plan.armed ? 12:10,plan.armed ? bg:ink,31,.center,true)
    }
}

/// A missed kick must not renumber the whole phrase. Adjust the timestamp
/// within its own beat only, leaving the DJ's subdivisions in that interval.
struct RulerPulses {
    let origin:Double,beat:Double,observed:[Double]?
    func time(_ n:Int)->Double {
        let ideal=origin+Double(n)*beat
        guard n>=0,let points=observed,!points.isEmpty else{return ideal}
        var l=0,r=points.count
        while l<r {
            let i=(l+r)/2
            if points[i]<ideal {l=i+1}else{r=i}
        }
        var closest=l==points.count ? points[l-1]:points[l]
        if l>0 && abs(points[l-1]-ideal)<abs(closest-ideal) {closest=points[l-1]}
        guard abs(closest-ideal)<=min(beat*0.24,0.105) else{return ideal}
        return closest
    }
    func number(at seconds:Double)->Int {
        let n=Int(floor((seconds-origin)/beat))
        if time(n+1)<=seconds {return n+1}
        return time(n)>seconds ? n-1:n
    }
}
