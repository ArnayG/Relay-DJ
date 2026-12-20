import Foundation

/// A measured release, band entry or hook. A local period describes the
/// evidence at this cue only and must never become a playback tempo.
struct LandingCue: Decodable {
    let version, frames, size, rate: Int
    let file, sectionDigest, beatDigest, kind: String
    let modified, bpm, grid, score: Double
    let at: Double?
    let localPeriod: Double?
    let localBeats, localErrorMS: Int?

    private static func location(_ url: URL) -> URL {
        dataRoot.appendingPathComponent("drops")
            .appendingPathComponent(TrackAnalysis.hash(url.path) + ".json")
    }

    static func stamp(_ url: URL) -> String {
        let s = TrackAnalysis.stamp(location(url))
        return s.isEmpty ? "" : ".section1." + s
    }

    static func read(_ track: Track) -> Self? {
        guard let url = track.file, let a = track.analysis else { return nil }
        let path = location(url)
        guard let bytes = try? path.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              bytes <= 8192, let row = decodeLocal(Self.self, at: path),
              row.version == 1, row.frames == a.frames, row.rate == 44100,
              row.file == TrackAnalysis.hash(url.path), row.sectionDigest.count == 64,
              row.beatDigest.isEmpty == (a.neuralStamp == nil),
              row.beatDigest.isEmpty || row.beatDigest.count == 64,
              row.bpm == a.bpm, row.grid == a.grid,
              let info = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              info.fileSize == row.size, let date = info.contentModificationDate,
              abs(date.timeIntervalSince1970 - row.modified) < 0.001,
              (0...1).contains(row.score), a.stamp == TrackAnalysis.stamp(url)
        else { return nil }
        if !row.beatDigest.isEmpty {
            struct Header: Decodable { let beatDigest: String }
            let fit = MusicStructure.location(url, dataRoot)
            guard let size = try? fit.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size < 2_000_000, let header = decodeLocal(Header.self, at: fit),
                  header.beatDigest == row.beatDigest else { return nil }
        }
        if let period=row.localPeriod {
            guard ["entry","hook","drop"].contains(row.kind),!row.beatDigest.isEmpty,
                  let at=row.at,at.isFinite,(0.25...1.5).contains(period),
                  let n=row.localBeats,n==8 || n==12,
                  let error=row.localErrorMS,(0...60).contains(error),
                  row.score>=0.55,at>=max(6,8*period),at+12*period<=a.seconds else{return nil}
            return row
        }
        guard row.localBeats==nil,row.localErrorMS==nil else{return nil}
        switch row.kind {
        case "none":
            guard row.at == nil, row.score == 0 else { return nil }
        case "drop", "hook":
            guard (35...240).contains(a.bpm), let at = row.at, row.score >= 0.45,
                  at.isFinite, at >= 0, at < a.seconds - 8 * 60 / a.bpm else { return nil }
        default: return nil
        }
        return row
    }
}
