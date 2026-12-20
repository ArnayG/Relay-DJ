// swiftc -O -D MOMENT_CHECK Native/LyricMoments*.swift Native/StageFilm*.swift Tools/check-lyric-moments.swift -o .build/check-moments
// Run with --metal to test actual pixels. No songs or audio devices needed.
#if MOMENT_CHECK
import AppKit
import simd

struct VJFrame {
    let g:CGContext
    let width,height,t,pulse,low,mid,high,cross:Double
}
struct Word:Decodable {let word:String,start:Double,end:Double,confidence:Double}
struct Caption {let words:[Word]}

@main
struct CheckLyricMoments {
    typealias Act=LyricMoment.Act
    static func line(_ text:String,_ start:Double,_ confidence:Double=1)->Caption {
        let words=text.split(separator:" ").enumerated().map{i,token in
            let t=start+Double(i)*0.28
            return Word(word:String(token),start:t,end:t+0.24,confidence:confidence)
        }
        return Caption(words:words)
    }
    static func check(_ ok:Bool,_ message:String) {
        if !ok {print("FAILED",message);exit(1)}
    }
    static func matching() {
        let hook=[line("Off, off OFF!",8),line("with your heads.",9)]
        let score=LyricMoment.score(hook)
        check(score.count==1 && score[0].act == .release,"hook across caption boundary")
        let cue=score[0]
        check(cue.marks.count==6 && abs(cue.hit-9.56)<0.00001,"unshifted word clock")
        for now in [9.56,5,9.7,9.56,12,cue.start,cue.end,8.11] {
            let value=LyricMoment.playing(score,at:now)
            check((value != nil)==(cue.start<=now && now<cue.end),"seek, hold or replay")
        }
        let shifted=LyricMoment.score([line("off with your heads",25)])[0]
        check(abs(shifted.hit-25.84)<0.00001,"retimed source")
        let isolated=[line("off",1),line("with your heads",7)]
        check(LyricMoment.score(isolated).isEmpty,"false match across a rest")
        check(LyricMoment.score([line("heads",1)]).isEmpty,"head word alone")
        check(LyricMoment.score([line("don't stop",1)]).isEmpty,"negated stop command")
        check(LyricMoment.score([line("off-off-off with your heads",2)]).first?.act == .release,"hyphenated repetition")
        check(LyricMoment.score([line("fireworks",1,0.12)]).isEmpty,"uncertain token")
        let cases:[(String,Act)]=[("corazón",.heart),("lágrimas",.tears),("रात",.moon),
            ("आँखों",.iris),("dil",.heart),("ਅੱਖਾਂ",.iris),("ਢੋਲ",.radio),("fuego",.ignite),
            ("강남스타일",.disco),("broken heart",.split),("drop the bass",.radio),("put a ring",.rings)]
        for (text,act) in cases {
            let row=LyricMoment.score([line(text,3)])
            check(row.count==1 && row[0].act==act,"phrase "+text)
        }
        let repeatTest=LyricMoment.score((0..<100).map{line("disco",Double($0))})
        check(repeatTest.count==3,"cooldown")
        let rules=LyricPhrases.rules.values.flatMap{$0}
        check(Set(rules.map(\.act))==Set(Act.allCases),"missing trigger")
        print(rules.count,"trigger rules across",Act.allCases.count,"actions")
    }
    static func rendering(_ gpu:Bool) {
        let w=480,h=270
        let context=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.translateBy(x:Double(w)/2,y:Double(h)/2)
        var families=Set<LyricMoment.Film>(),shots=0
        var samples=[Double]()
        for (i,act) in Act.allCases.enumerated() {
            let cue=LyricMoment(act:act,start:0.35,hit:2,end:5.8,marks:[0.58,0.98,1.38,1.54,1.8,2],seed:UInt32(i+470))
            families.insert(cue.direction.0)
            check(cue.opacity(at:cue.start)==0 && cue.opacity(at:cue.end)==0 &&
                  cue.opacity(at:cue.hit)==1 && cue.opacity(at:cue.hit+1.6)==1,"scene must own the screen")
            var last:Data?
            for t in [1.78,2.00,2.27,3.63] {
                let profile=cue.exposure(at:t,tint:0x98c6ed)
                check(profile==cue.exposure(at:t,tint:0x98c6ed),"unstable seek")
                guard gpu else{continue}
                let frame=VJFrame(g:context,width:Double(w),height:Double(h),t:t,pulse:0.11,low:0.72,
                                  mid:0.42,high:0.47,cross:0.5)
                let begin=Date()
                guard let image=StageFilm.image(frame,StageFilm.lyricID,2*t,0.33,offline:true,
                    pressure:false,look:profile),let pixels=image.dataProvider?.data else{
                    check(false,"render failed \(act)");return
                }
                samples.append(Date().timeIntervalSince(begin)*1000)
                let data=pixels as Data
                check(image.width*image.height*4==data.count,"bad frame size")
                let lit=data.withUnsafeBytes { bytes -> Int in
                    let p=bytes.bindMemory(to:UInt32.self)
                    var count=0
                    for i in stride(from:0,to:p.count,by:71) {
                        check(p[i]>>24==255,"transparent object pass")
                        if p[i]&0x00f0f0f0 != 0 {count+=1}
                    }
                    return count
                }
                check(lit>image.width*image.height/355,"insufficient exposure \(act)")
                check(last != data,"stalled motion \(act)")
                last=data;shots+=1
            }
        }
        check(families==Set(LyricMoment.Film.allCases),"missing family")
        print("Validated",Act.allCases.count,"directions in",families.count,"full-screen environments")
        if shots>0 {
            samples.sort()
            print(shots,"opaque frames",String(format:"%.2f ms median / %.2f ms p95",samples[shots/2],samples[shots*95/100]))
        }
    }
    static func main() {
        matching()
        rendering(CommandLine.arguments.contains("--metal"))
    }
}
#endif
