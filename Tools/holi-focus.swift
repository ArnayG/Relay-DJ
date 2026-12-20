// Offline focus pull for the 25 fps Balam edit. Only anonymous screen
// coordinates are used. Run from the project root, before the performance.
import AVFoundation
import Vision

let root=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent(".build/balam")
let asset=AVURLAsset(url:root.appendingPathComponent("Original.mp4"))
let reader=try AVAssetReader(asset:asset)
let track=asset.tracks(withMediaType:.video)[0]
precondition(abs(track.nominalFrameRate-25)<0.01 && track.naturalSize.width==1280)
let output=AVAssetReaderTrackOutput(track:track,outputSettings:[
    kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
output.alwaysCopiesSampleData=false
reader.add(output)
precondition(reader.startReading())
var previous=[Int]()
var points=[[[Double]]]()
while let sample=output.copyNextSampleBuffer() {
    try autoreleasepool {
        guard let image=CMSampleBufferGetImageBuffer(sample) else{return}
        let frame=Int((CMSampleBufferGetPresentationTimeStamp(sample).seconds*25).rounded())
        CVPixelBufferLockBaseAddress(image,.readOnly)
        let base=CVPixelBufferGetBaseAddress(image)!,stride=CVPixelBufferGetBytesPerRow(image)
        var grey=[Int]()
        for y in 0..<12 {
            let row=base.advanced(by:stride*(110+42*y)).assumingMemoryBound(to:UInt8.self)
            for x in 0..<24 {
                let k=4*(24+53*x)
                grey.append((Int(row[k])+Int(row[k+1])*2+Int(row[k+2]))/4)
            }
        }
        CVPixelBufferUnlockBaseAddress(image,.readOnly)
        let change=zip(previous,grey).reduce(0){$0+abs($1.0-$1.1)}/grey.count
        previous=grey
        var item=[[Double(frame),Double(change)]]
        if frame%3==0 || change>25 {
            let request=VNDetectFaceRectanglesRequest()
            try VNImageRequestHandler(cvPixelBuffer:image,orientation:.up).perform([request])
            for face in request.results ?? [] {
                let rect=face.boundingBox
                if rect.height>0.042 && rect.maxY<0.94 && rect.minY>0.18 {
                    item.append([rect.midX,1-rect.midY,rect.height,Double(face.confidence)])
                }
            }
        }
        points.append(item)
    }
}
precondition(reader.status == .completed && points.count>6400)
try JSONEncoder().encode(points).write(to:root.appendingPathComponent("observations.json"),options:.atomic)
print(points.count,"frames,",points.filter{$0.count>1}.count,"with focus samples")
