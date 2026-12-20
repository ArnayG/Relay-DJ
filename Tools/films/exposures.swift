// Offline shot analysis. No image or identification leaves the Mac.
// Arguments are private source, JSON output, playback marker.
import AVFoundation
import Vision

enum ScanError:Error {case asset,decode,inputs}
guard CommandLine.arguments.count==4 else{throw ScanError.inputs}
let url=URL(fileURLWithPath:CommandLine.arguments[1])
let destination=URL(fileURLWithPath:CommandLine.arguments[2])
let marker=URL(fileURLWithPath:CommandLine.arguments[3])
let asset=AVURLAsset(url:url)
let reader=try AVAssetReader(asset:asset)
guard let track=asset.tracks(withMediaType:.video).first else{throw ScanError.asset}
let fps=Double(track.nominalFrameRate)
guard (12...61).contains(fps) else{throw ScanError.asset}
let output=AVAssetReaderTrackOutput(track:track,outputSettings:[
    kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
    kCVPixelBufferIOSurfacePropertiesKey as String:[:] as [String:Any]])
output.alwaysCopiesSampleData=false
guard reader.canAdd(output) else{throw ScanError.decode}
reader.add(output)
guard reader.startReading() else{throw ScanError.decode}

var prior=[Int]()
var points=[[[Double]]]()
var activity=[[Double]]()
var deadline = -1.0
let nx=48,ny=30
let detector=VNDetectFaceRectanglesRequest()
while let sample=output.copyNextSampleBuffer() {
    try autoreleasepool {
        if points.count%45==0 {
            while let at=try? marker.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
                  -at.timeIntervalSinceNow<6 { Thread.sleep(forTimeInterval:3) }
        }
        guard let image=CMSampleBufferGetImageBuffer(sample) else{throw ScanError.decode}
        let t=CMSampleBufferGetPresentationTimeStamp(sample).seconds
        let w=CVPixelBufferGetWidth(image),h=CVPixelBufferGetHeight(image)
        guard CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess else{throw ScanError.decode}
        let base=CVPixelBufferGetBaseAddress(image)!,stride=CVPixelBufferGetBytesPerRow(image)
        var grey=[Int](),change=0
        var xsum=0.0,ysum=0.0,mass=0.0,r=0.0,g=0.0,b=0.0
        var top=ny,bottom=0
        grey.reserveCapacity(nx*ny)
        for y in 0..<ny {
            let row=base.advanced(by:stride*((2*y+1)*h/(2*ny))).assumingMemoryBound(to:UInt8.self)
            var light=0
            for x in 0..<nx {
                let k=4*((2*x+1)*w/(2*nx))
                let red=Int(row[k+2]),green=Int(row[k+1]),blue=Int(row[k])
                let l=(red+green*2+blue)/4
                light+=l
                let delta=prior.isEmpty ? 0:abs(prior[grey.count]-l)
                change+=delta
                let highlight=max(0,l-128),movement=max(0,delta-22)
                let weight=Double(1+highlight*highlight/6+movement*movement)
                mass+=weight;xsum+=weight*(Double(x)+0.5);ysum+=weight*(Double(y)+0.5)
                r+=weight*Double(red);g+=weight*Double(green);b+=weight*Double(blue)
                grey.append(l)
            }
            if light>nx*12 {top=min(top,y);bottom=max(bottom,y)}
        }
        CVPixelBufferUnlockBaseAddress(image,.readOnly)
        change/=grey.count;prior=grey
        let moment=[t,xsum/(mass*Double(nx)),ysum/(mass*Double(ny)),r/mass/255,g/mass/255,b/mass/255,
                    Double(top)/Double(ny),Double(bottom+1)/Double(ny)]
        activity.append(moment)
        var item=[[Double(points.count),Double(change)]]
        if t>=deadline || change>36 {
            let request=VNImageRequestHandler(cvPixelBuffer:image,orientation:.up)
            try request.perform([detector])
            for face in detector.results ?? [] {
                let rect=face.boundingBox
                if rect.height>0.042 && rect.midY>0.13 && rect.midY<0.94 {
                    item.append([rect.midX,1-rect.midY,rect.height,Double(face.confidence)])
                }
            }
            deadline=t+0.145
        }
        points.append(item)
    }
}
guard reader.status == .completed,points.count>80 else{throw ScanError.decode}
struct Camera:Encodable {let frames:[[[Double]]],lights:[[Double]]}
try JSONEncoder().encode(Camera(frames:points,lights:activity)).write(to:destination,options:.atomic)
print(points.count,"frames,",points.filter{$0.count>1}.count,"with focus samples")
