// Offline body landmarks for gesture-led stage drawings. Source time stays
// independent of the record and projection clocks. No photos are saved.
import AVFoundation
import Vision

enum MotionError:Error {case usage,asset,read,empty}
let args=CommandLine.arguments
guard args.count==4 || args.count==5 else{throw MotionError.usage}
let file=URL(fileURLWithPath:args[1]),output=URL(fileURLWithPath:args[2])
let marker=URL(fileURLWithPath:args[3]),limit=args.count==5 ? Double(args[4]) ?? .infinity:.infinity
let input=AVURLAsset(url:file)
guard let track=input.tracks(withMediaType:.video).first else {throw MotionError.asset}
let reader=try AVAssetReader(asset:input)
let frames=AVAssetReaderTrackOutput(track:track,outputSettings:[
    kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
    kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]])
frames.alwaysCopiesSampleData=false
guard reader.canAdd(frames) else{throw MotionError.read}
reader.add(frames)
guard reader.startReading() else{throw MotionError.read}
let detector=VNDetectHumanBodyPoseRequest()
typealias Joint=VNHumanBodyPoseObservation.JointName
let joints:[Joint]=[.nose,.neck,.leftShoulder,.rightShoulder,.leftElbow,.rightElbow,.leftWrist,.rightWrist,.root,.leftEar,.rightEar]
var sampleAt=0.0,last=[Int](),cut=0,views=0,width=1,height=1
var results=[[[Double]]]()
let started=Date()
var tick=0
while let sample=frames.copyNextSampleBuffer() {
    let pts=CMSampleBufferGetPresentationTimeStamp(sample).seconds
    if pts>limit {break}
    try autoreleasepool {
        if tick%16==0 {
            let date=try? URL(fileURLWithPath:marker.path).resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
            if let date,Date().timeIntervalSince(date)<6 {print("Playback active");exit(2)}
        }
        tick+=1
        guard let pixels=CMSampleBufferGetImageBuffer(sample) else{throw MotionError.read}
        let w=CVPixelBufferGetWidth(pixels),h=CVPixelBufferGetHeight(pixels)
        width=w;height=h
        // A cut cancels both the motion history and the next scheduled
        // sample. Keep frame-accurate cuts even when running Vision at 8 Hz.
        guard CVPixelBufferLockBaseAddress(pixels,.readOnly)==kCVReturnSuccess else{throw MotionError.read}
        let stride=CVPixelBufferGetBytesPerRow(pixels)
        let p=CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to:UInt8.self)
        var luma=[Int](),diff=0,total=0
        luma.reserveCapacity(384)
        for y in 0..<16 {
            for x in 0..<24 {
                let q=p+(h*(2*y+1)/32)*stride+4*(w*(2*x+1)/48)
                let u=(Int(q[0])+Int(q[1])*2+Int(q[2]))/4
                if !last.isEmpty {diff+=abs(u-last[luma.count])}
                total+=u;luma.append(u)
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels,.readOnly)
        last=luma
        if diff>36*luma.count {cut+=1;sampleAt=pts}
        guard pts+0.001>=sampleAt else{return}
        sampleAt=max(pts+0.075,sampleAt+0.125)
        var row=[[pts,Double(cut),Double(diff)/Double(luma.count)]]
        if total>9*luma.count && total<246*luma.count {
            let handler=VNImageRequestHandler(cvPixelBuffer:pixels,orientation:.up)
            try handler.perform([detector])
            for figure in (detector.results ?? []).prefix(5) {
                guard let points=try? figure.recognizedPoints(.all) else{continue}
                var line=[Double]()
                for key in joints {
                    if let point=points[key],point.confidence>=0.12 {
                        line.append(contentsOf:[point.location.x,1-point.location.y,Double(point.confidence)])
                    }else{line.append(contentsOf:[0,0,0])}
                }
                if max(line[5],line[8],line[11])>0.22 {row.append(line)}
            }
        }
        if row.count>1 {views+=1}
        results.append(row)
    }
}
guard reader.status == .completed || limit.isFinite,results.count>3 else{throw MotionError.empty}
struct Sheet:Encodable {
    let width:Int,height:Int
    let points:[[[Double]]]
}
try JSONEncoder().encode(Sheet(width:width,height:height,points:results)).write(to:output,options:.atomic)
print("Visible",views,"of",results.count,"frames",tick,"elapsed",Date().timeIntervalSince(started))
