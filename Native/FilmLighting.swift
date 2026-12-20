import Foundation

/// Resolve the two movie clocks on the same edit list as the picture.
/// No media or camera data is opened until this reaches the LED worker.
struct FilmLamp: Equatable {
    let name:String, frames:Int, seconds:Double, bytes:Int

    static func at(_ scene:Int?,_ t:Double)->Self? {
        guard let scene,t.isFinite else{return nil}
        switch scene {
        case -5:return .init(name:"dakiti-cut",frames:5129,seconds:max(0,t+0.256625),bytes:27_036_965)
        case -6:return .init(name:"tunak",frames:6409,seconds:DakitiFootage.tunakClock(t),bytes:12_666_936)
        case -7:return .init(name:"balam",frames:6490,seconds:DakitiFootage.holiClock(t),bytes:59_369_598)
        case ...(-100):
            guard let cut=FilmLibrary.shared.scene(scene) else{return nil}
            return .init(name:cut.videoID,frames:cut.frameCount,seconds:cut.exposure(t).seconds,bytes:cut.videoBytes)
        default:return nil
        }
    }
}

struct FilmLamps: Equatable {
    var first:FilmLamp?, second:FilmLamp?
    var position:Float=0
}

/// 128 light readings at six samples per second of the source film.
/// Runs only on the LED worker. The blend happens between measurements
/// on each deck's own film clock, including during loops and reverse jogs.
final class FilmPanels {
    static let cells=128
    static let dark=[SIMD4<Float>](repeating:.zero,count:cells)
    private struct Sheet {
        let name:String,frames:Int,bytes:Int,count:Int,readings:Data
        let checked:TimeInterval
    }
    private var sheets=[Sheet]()
    private let folder:URL
    init(folder:URL=LibraryFilm.root.appendingPathComponent("panels")){
        self.folder=folder
    }
    private func sheet(_ cue:FilmLamp)->Sheet {
        let now=ProcessInfo.processInfo.systemUptime
        if let i=sheets.firstIndex(where:{$0.name==cue.name && $0.frames==cue.frames && $0.bytes==cue.bytes}) {
            let previous=sheets[i]
            if previous.count>0 || now-previous.checked<12 {
                if i>0 {sheets.swapAt(0,i)}
                return previous
            }
            sheets.remove(at:i)
        }
        let url=folder.appendingPathComponent(cue.name+".bin")
        var n=0,data=Data()
        if let file=try? Data(contentsOf:url,options:.mappedIfSafe),file.count>=16,
           file.count<=16+5400*Self.cells*3 {
            file.withUnsafeBytes { raw in
                func field(_ i:Int)->Int{Int(UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:i*4,as:UInt32.self)))}
                let count=field(2)
                if field(0)==0x31474c52,field(1)==cue.frames,field(3)==cue.bytes,
                   count>1,16+count*Self.cells*3==file.count {
                    n=count;data=file
                }
            }
        }
        let item=Sheet(name:cue.name,frames:cue.frames,bytes:cue.bytes,count:n,readings:data,checked:now)
        if sheets.count==2 {sheets.removeLast()}
        sheets.insert(item,at:0)
        return item
    }
    /// A physical handoff goes through each fixture exactly once. A loop
    /// can repeat in the audio without jumping the whole room back to A.
    static func blend(_ t:Float,cell:Int,kind:Int,reverse:Bool)->Float {
        let x=cell%16,y=cell/16
        let column=reverse ? 15-x:x
        let start:Float,span:Float
        switch kind {
        case 3,10,14,17,34:
            // Hats enter over the departing bass. Leave a band through
            // the centre for the vocal, then hand the floor to the kick.
            let band=kind==14 ? abs(2*y-7) : y
            if band<2 {start=0.04;span=0.48}
            else if band>=5 {start=0.39;span=0.22}
            else {start=0.29;span=0.60}
        case 5,16,19,25,27:
            // Alternating shutters advance from one end of the stage.
            start=0.04+Float(column%4)*0.156+Float(column/4)*0.027
            span=0.36
        case 4,29,32,35,36:
            // Four pairs of pads answer one another in two rows.
            let pad=column/4+(y/4)*4
            start=0.04+Float((pad*5)%8)*0.086
            span=0.31
        case 1,7,11,18,26,30:
            start=0.03+Float(column)*0.023
            span=0.60
        case 6,8,13,15,20,22:
            start=0.04+Float(abs(2*x-15)+abs(2*y-7))*0.023
            span=0.43
        default:start=0.08;span=0.84
        }
        let u=min(Float(1),max(0,(t-start)/span))
        return u*u*(3-2*u)
    }
    func read(_ lamps:FilmLamps,kind:Int=0,reverse:Bool=false)->[SIMD4<Float>] {
        var output=Self.dark
        let p=min(Float(1),max(0,lamps.position))
        func expose(_ cue:FilmLamp?,incoming:Bool) {
            guard (incoming ? p>0:p<1),let cue,cue.seconds.isFinite else{return}
            let item=sheet(cue)
            guard item.count>1 else{return}
            let t=clamp(cue.seconds*6-0.5,0,Double(item.count-1))
            let lo=Int(t),hi=min(lo+1,item.count-1)
            let blend=Float(t-Double(lo))
            let f=SIMD4<Float>(repeating:blend)
            item.readings.withUnsafeBytes { bytes in
                let src=bytes.bindMemory(to:UInt8.self)
                for i in 0..<Self.cells {
                    func sample(_ frame:Int)->SIMD4<Float>{
                        let j=16+3*(frame*Self.cells+i)
                        return SIMD4(Float(src[j]),Float(src[j+1]),Float(src[j+2]),255)
                    }
                    let a=sample(lo)
                    let b=p>0 && p<1 ? Self.blend(p,cell:i,kind:kind,reverse:reverse):p
                    let gain=(incoming ? b:1-b)/255
                    output[i]+=(a+(sample(hi)-a)*f)*gain
                }
            }
        }
        expose(lamps.first,incoming:false);expose(lamps.second,incoming:true)
        return output
    }
}

/// Read the stored highlight colour and centre of motion. A symmetric
/// shutter gives the same result after a seek, a loop or a reverse jog.
/// The wall never requests a second movie decoder.
final class FilmLighting {
    struct Light {
        var color:SIMD4<Float> = .zero
        var focus:SIMD4<Float> = .init(0.5,0.5,0,0)
    }
    private struct Entry {
        let name:String,frames:Int,sheet:FocusSheet?
    }
    private var readers=[Entry]()

    private func sheet(_ cue:FilmLamp)->FocusSheet? {
        if let i=readers.firstIndex(where:{$0.name==cue.name && $0.frames==cue.frames}) {
            if i>0 {readers.swapAt(0,i)}
            return readers[0].sheet
        }
        let url=LibraryFilm.root.appendingPathComponent("camera/\(cue.name).bin")
        let sheet=FocusSheet(url,count:cue.frames)
        if readers.count==2 {readers.removeLast()}
        readers.insert(Entry(name:cue.name,frames:cue.frames,sheet:sheet),at:0)
        return sheet
    }

    private func read(_ cue:FilmLamp?)->Light {
        guard let cue,let sheet=sheet(cue),cue.seconds.isFinite else{return Light()}
        // Weight neighbouring samples by clock distance, not frame count.
        // Hold a colour across a fast edit and ignore highlights clipped to white.
        var rgb=SIMD3<Float>.zero,motion=SIMD3<Float>.zero
        var mass:Float=0,weight:Float=0
        let step=0.125,center=floor(cue.seconds/step)*step
        for j in -11...12 {
            let time=center+Double(j)*step
            if time<0 {continue}
            let point=sheet.at(time)
            guard point.timing.y<=point.timing.z,point.timing.z>0,
                  point.light.x.isFinite,point.light.y.isFinite,point.light.z.isFinite,
                  point.motion.x.isFinite,point.motion.y.isFinite,point.motion.z.isFinite else{continue}
            let d=Float((time-cue.seconds)/1.5),falloff=max(0,1-d*d)
            let w=falloff*falloff
            let value=SIMD3(point.light.x,point.light.y,point.light.z)
            let chroma=min(1,max(0,value.max()-value.min())*4)
            let gain=w*(0.18+chroma)
            rgb+=value*gain;mass+=gain
            motion+=SIMD3(point.motion.x,point.motion.y,point.motion.z)*w;weight+=w
        }
        guard mass>0.001,weight>0.001 else{return Light()}
        rgb/=mass;motion/=weight
        let shade=rgb.min(),light=rgb.max(),range=max(0,light-shade)
        // Leave silver light on monochrome footage. Push coloured light
        // towards the dye of the shot without following its brightness.
        let strength=min(1,range/0.14)
        let dye=(rgb-SIMD3(repeating:shade))/max(0.016,range)
        let silver=SIMD3<Float>(0.72,0.84,1)
        let tint=silver*(1-strength)+(dye*0.91+SIMD3(repeating:0.09))*strength
        let activity=min(1,max(0,motion.z*1.67))
        return Light(color:SIMD4(tint,1),focus:SIMD4(min(1,max(0,motion.x)),min(1,max(0,motion.y)),activity,strength))
    }

    func light(_ cue:FilmLamps)->Light {
        let p=min(1,max(0,(cue.position-0.08)/0.84))
        guard p>0 else{return read(cue.first)}
        guard p<1 else{return read(cue.second)}
        let a=read(cue.first),b=read(cue.second)
        let w=p*p*(3-2*p)
        if a.color.w==0 {var result=b;result.color.w*=w;return result}
        if b.color.w==0 {var result=a;result.color.w*=1-w;return result}
        return Light(color:a.color+(b.color-a.color)*w,focus:a.focus+(b.focus-a.focus)*w)
    }
}
