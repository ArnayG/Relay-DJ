import Foundation

/// A private edit decision list. The album clock is the only transport.
/// Scene IDs are per recording, even when two films use the same GPU pass.
struct LibraryFilm: Decodable {
    static let root = dataRoot.appendingPathComponent("films")
    static let shader = -8
    let key, fileKey, videoID: String
    let sourceKind: String?
    let panoramaSource: String?
    var printedWords: Bool { sourceKind=="Lyric video" || videoID=="GGlTV5HYywc" }
    let version, cameraVersion, videoBytes, audioBytes, frameCount, width, height: Int
    let videoTime, audioTime, duration, length, fps, coverage, quality: Double
    let shots, focused: Int
    let spans: [[Double]]
    // Only the in-order portion of the original timing proof reaches the
    // screen. The rest is kept for verification and future edit decisions.
    let screenSpans: [[Double]]?
    var screening: [[Double]] { screenSpans ?? spans }
    let interludes: [[Double]]?
    static func authoredBreaks(_ scene:Int)->[[Double]]? {
        switch scene {
        case -5:return [[97.94,106.67],[163.43,172.16]]
        case -6:return [[77.9,84.3],[183.0,189.83],[196.22,202.61]]
        case -7:return [[117.28,125.28],[161.28,177.28],[237.28,245.28]]
        default:return nil
        }
    }
    var scene: Int { -100 - (Int(fileKey.prefix(12), radix: 16) ?? 0) }
    var url: URL { Self.root.appendingPathComponent("inbox/\(videoID).mp4") }
    var cameraURL: URL { Self.root.appendingPathComponent("camera/\(videoID).bin") }

    func matches(_ stamp: String, _ seconds: Double?) -> Bool {
        guard let seconds, abs(seconds-duration) < 0.12,
              let split = stamp.firstIndex(of: "-"),
              Int(stamp[..<split]) == audioBytes,
              let time = Double(stamp[stamp.index(after: split)...]) else { return false }
        return abs(time-audioTime) < 0.001
    }

    var valid: Bool {
        guard version == 1, cameraVersion == 2, videoID.utf8.count == 11,
              videoID.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              fileKey.count == 64, key.count == 24, (key+fileKey).allSatisfy(\.isHexDigit),
              (12...61).contains(fps), (65...850).contains(length), duration > 0,
              (160...2048).contains(width), (144...1080).contains(height),
              (80...54000).contains(frameCount), shots > 0,
              (0.60...1.001).contains(coverage), quality > 0.20,
              !spans.isEmpty, spans.count < 320 else { return false }
        var last = 0.0, matched = 0.0
        for span in spans {
            guard span.count == 4, span[0] >= last, span[1] > span[0],
                  span[1] <= duration+0.01, (0.89...1.11).contains(span[2]),
                  span[0]*span[2]+span[3] >= -0.02,
                  span[1]*span[2]+span[3] <= length+0.3 else { return false }
            matched += span[1]-span[0]
            last = span[1]
        }
        if let selected=screenSpans {
            guard !selected.isEmpty, selected.count<=spans.count else{return false}
            var album=0.0, movie = -0.02, cursor=0
            for shot in selected {
                guard shot.count==4, shot[0]>=album, shot[1]>shot[0],
                      shot[0]*shot[2]+shot[3]>=movie-1e-7 else{return false}
                while cursor<spans.count && spans[cursor][1]<=shot[0]{cursor+=1}
                guard cursor<spans.count else{return false}
                let proof=spans[cursor]
                guard shot[0]>=proof[0],shot[1]<=proof[1],
                      shot[2]==proof[2],shot[3]==proof[3] else{return false}
                album=shot[1]
                movie=album*shot[2]+shot[3]
                cursor+=1
            }
        }
        guard abs(coverage-matched/duration) < 0.001,
              let source = try? url.resourceValues(forKeys: [.fileSizeKey,.contentModificationDateKey]),
              let stamp = source.contentModificationDate,
              source.fileSize == videoBytes, abs(stamp.timeIntervalSince1970-videoTime) < 0.001,
              (try? cameraURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) == frameCount*80
        else { return false }
        return true
    }

    /// Where one edition omits music, develop a light exposure from adjacent
    /// footage. Do not continue lip sync across a missing verse. Return to
    /// the measured time at the next witness, including repeated choruses.
    func exposure(_ time: Double) -> (seconds: Double, veil: Float) {
        let spans = screening
        let t = clamp(time,0,duration)
        func safe(_ x: Double) -> Double { clamp(x,0,length-1.6/fps) }
        func fade(_ d: Double) -> Float {
            let p = clamp(d/0.42)
            return Float(1 - p*p*(3-2*p))
        }
        var before: [Double]?
        for (i,s) in spans.enumerated() {
            if t < s[0] {
                let start = before?[1] ?? 0
                let b = s[0]*s[2]+s[3]
                let a = min(b,before.map { $0[1]*$0[2]+$0[3] } ?? 0)
                let x = (t-start)/max(0.001,s[0]-start)
                // No fast-forward or reverse pans over skipped dialogue.
                let source = (b >= a && b-a < (s[0]-start)*1.2) ? a+(b-a)*x :
                    (x < 0.5 ? a+0.45*(t-start) : b-0.45*(s[0]-t))
                return (safe(source),1)
            }
            if t <= s[1] {
                let next = i+1 < spans.count ? spans[i+1][0] : duration
                let left = s[0]-(before?[1] ?? 0) > 0.05 ? fade(t-s[0]) : 0
                let right = next-s[1] > 0.05 ? fade(s[1]-t) : 0
                return (safe(t*s[2]+s[3]),max(left,right))
            }
            before = s
        }
        guard let s = before else { return (0,1) }
        return (safe(s[1]*s[2]+s[3]+(t-s[1])*0.45),1)
    }
}

/// Read once on the film worker. A snapshot never owns any decoded video.
/// Check tools can explicitly preload it before constructing the first stage.
final class FilmLibrary: @unchecked Sendable {
    static let shared = FilmLibrary()
    private var byFile = [String:LibraryFilm]()
    private struct LocalRecording: Decodable {
        let file,record,sha,token:String
    }
    private var local = [String:(String,LibraryFilm)]()
    private var scenes = [Int:LibraryFilm]()
    private let lock = NSLock()
    private var loaded = false
    private var revision = 0
    private var lastChange: Date?
    private var refreshing = false
    private var nextRefresh = 0.0

    var generation: Int {
        lock.lock()
        defer { lock.unlock() }
        return revision
    }

    func scene(_ id: Int) -> LibraryFilm? {
        lock.lock()
        defer { lock.unlock() }
        return scenes[id]
    }

    func previewBreaks(fileKey:String,source:String) -> [[Double]] {
        if let scene=["dakiti-cut":-5,"tunak":-6,"balam":-7][source] {
            return LibraryFilm.authoredBreaks(scene) ?? []
        }
        lock.lock()
        defer { lock.unlock() }
        guard let film=byFile[fileKey],film.videoID==source else{return []}
        return film.interludes ?? []
    }

    func film(_ track: Track, duration: Double?) -> LibraryFilm? {
        guard let path = track.file?.path else { return nil }
        let key = TrackAnalysis.hash(path)
        lock.lock()
        let candidate = byFile[key]
        lock.unlock()
        guard let item = candidate,
              item.key == String(TrackAnalysis.hash(track.song.record).prefix(24)),
              item.matches(track.analysis?.stamp ?? TrackAnalysis.stamp(URL(fileURLWithPath:path)), duration)
        else { return nil }
        return item
    }

    /// No file I/O or hashing in the browser paint loop. Only count the
    /// exact local path and analysis stamp checked by the offline manifest.
    func contains(_ t:Track) -> Bool {
        guard let file=t.file,let a=t.analysis else{return false}
        switch t.song.record {
        case "badbunny|dakiti":return abs(a.seconds-205.09)<1.5 && DakitiFootage.installed
        case TunakPivot.record:return abs(a.seconds-303.13)<0.15 && DakitiFootage.tunakInstalled
        case HoliBreak.record:return abs(a.seconds-288.9)<0.15 && DakitiFootage.holiInstalled
        default:break
        }
        let key=file.path
        lock.lock()
        let entry=local[key]
        lock.unlock()
        return entry?.0==t.song.record && entry?.1.matches(a.stamp,a.seconds)==true
    }

    /// The only synchronous callers are the film worker and offline tests.
    /// A throttled refresh lets a running copy pick up newly prepared films.
    func refresh(wait: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if refreshing || (!wait && now < nextRefresh) { lock.unlock(); return }
        refreshing = true
        nextRefresh = now + 12
        lock.unlock()
        if wait { load() }
        else { DispatchQueue.global(qos:.utility).async { self.load() } }
    }

    private func load() {
        defer { lock.lock(); refreshing=false; lock.unlock() }
        let url = LibraryFilm.root.appendingPathComponent("catalog.json")
        let stamp = try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
        if loaded && stamp == lastChange { return }
        var files = [String:LibraryFilm](), active = [Int:LibraryFilm]()
        if let stamp {
            guard let items = decodeLocal([LibraryFilm].self,at:url) else { return }
            for item in items where item.valid && active[item.scene] == nil {
                files[item.fileKey] = item
                active[item.scene] = item
            }
            lastChange = stamp
        } else { lastChange = nil }
        var pathMap=[String:(String,LibraryFilm)]()
        let manifest=LibraryFilm.root.appendingPathComponent("library.json")
        for row in decodeLocal([LocalRecording].self,at:manifest) ?? [] {
            guard let cut=files[row.sha],row.token==cut.key,
                  TrackAnalysis.hash(row.file)==row.sha,
                  String(TrackAnalysis.hash(row.record).prefix(24))==row.token else{continue}
            pathMap[row.file]=(row.record,cut)
        }
        lock.lock()
        loaded=true
        local=pathMap
        byFile=files
        scenes=active
        revision += 1
        lock.unlock()
    }
}

/// Memory-map the two visible focus sheets, using source timestamps rather
/// than assuming a constant 25 fps. Seek and reverse jog have no hidden state.
struct FilmFocus {
    var first,second,motion,light,timing: SIMD4<Float>
    static let neutral = Self(first:.zero,second:.zero,motion:.init(0.5,0.5,0,1),
                              light:.init(0.5,0.5,0.5,0),timing:.zero)
}

struct FocusSheet {
    private let data: Data
    private let count: Int
    init?(_ url: URL, count: Int) {
        guard MemoryLayout<FilmFocus>.stride == 80,
              let bytes=try? Data(contentsOf:url,options:.mappedIfSafe),
              bytes.count==count*80, count>0 else { return nil }
        self.data=bytes
        self.count=count
    }
    func at(_ seconds: Double) -> FilmFocus {
        data.withUnsafeBytes { bytes in
            func row(_ i: Int) -> FilmFocus { bytes.loadUnaligned(fromByteOffset:i*80,as:FilmFocus.self) }
            let t=Float(seconds)
            var lo=0,hi=count-1
            while lo < hi {
                let m=(lo+hi)/2
                if row(m).timing.x<t {lo=m+1} else {hi=m}
            }
            if lo>0 && t-row(lo-1).timing.x < row(lo).timing.x-t {lo-=1}
            let r=row(lo)
            guard abs(r.timing.x-t)<0.35 else{return .neutral}
            return r
        }
    }
}
