import AppKit

/// Eight album positions from the installed edit. Reading this sheet
/// never starts a movie decoder or changes either deck.
struct PreviewShots:Codable {
    struct Frame:Codable {
        let time:Int
        let jpeg:Data
    }
    let fileKey:String,source:String,edition:Int64
    let frames:[Frame]
    static let count=8
    static var directory:URL {LibraryFilm.root.appendingPathComponent("shots",isDirectory:true)}
    static func address(_ key:String)->URL? {
        guard key.count==64,key.allSatisfy(\.isHexDigit) else{return nil}
        return directory.appendingPathComponent(key+".plist")
    }
    func publish()throws {
        guard let url=Self.address(fileKey) else{throw BuildFailure("Invalid preview key")}
        let encoder=PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to:url,options:.atomic)
    }
    static func read(_ key:String,source:String,edition:Int64?,duration:Double)->PreviewShots? {
        guard let edition,let url=address(key),duration.isFinite,
              let meta=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              meta.isRegularFile==true,meta.isSymbolicLink==false,(100...2_000_000).contains(meta.fileSize ?? 0),
              let data=try? Data(contentsOf:url),let value=try? PropertyListDecoder().decode(Self.self,from:data),
              value.fileKey==key,value.edition==edition,value.source==source,value.frames.count==count
        else{return nil}
        var previous = -1
        for frame in value.frames {
            guard frame.time>previous,Double(frame.time)<=duration-2,frame.jpeg.count<220_000,
                  frame.jpeg.starts(with:[0xff,0xd8]) else{return nil}
            previous=frame.time
        }
        return value
    }
}

/// A contact print, with the album time on each frame. A button also
/// works from the keyboard or VoiceOver when the mouse is on the decks.
final class ShotButton:NSButton {
    let time:Int
    private let still:NSImage,stamp:String
    var chosen=false {didSet{if chosen != oldValue {needsDisplay=true}}}
    init?(_ frame:PreviewShots.Frame,rect:R) {
        guard let photo=NSImage(data:frame.jpeg),photo.size.width>0 else{return nil}
        time=frame.time
        stamp=String(format:"%d:%02d",time/60,time%60)
        still=photo
        super.init(frame:rect)
        title=""
        isBordered=false
        setButtonType(.momentaryChange)
        setAccessibilityLabel("Start preview at "+stamp)
        toolTip="Start at "+stamp
    }
    required init?(coder:NSCoder){nil}
    override func draw(_ rect:NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        let box=bounds.insetBy(dx:1,dy:1)
        still.draw(in:box,from:.zero,operation:.sourceOver,fraction:isHighlighted ? 0.58:1,
                   respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high.rawValue])
        let y=isFlipped ? bounds.height-16:1
        NSColor.black.withAlphaComponent(0.71).setFill()
        R(x:1,y:y,width:39,height:15).fill()
        (stamp as NSString).draw(at:NSPoint(x:5,y:y+1),
           withAttributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:10,weight:.semibold),
                           .foregroundColor:NSColor.white])
        if chosen || isHighlighted {
            NSColor(calibratedRed:1,green:0.68,blue:0.24,alpha:1).setStroke()
            let edge=NSBezierPath(rect:box);edge.lineWidth=2;edge.stroke()
        }
    }
}
