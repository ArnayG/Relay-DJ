import Foundation

/// Local to one lyric scan worker. The stage, mixer and render callbacks never
/// need ICU, disk access or a language model. See Tools/romanize.py.
final class RomanLyrics {
    private struct Table: Decodable {
        let version: Int
        let forms: [String: String]
    }

    private let file: URL
    private let size: Int
    private var fallback = [String: String]()
    private static let version = 1
    let stamp: String

    init(root: URL) {
        file = root.appendingPathComponent("roman-lyrics.json")
        let info = try? FileManager.default.attributesOfItem(atPath: file.path)
        let modified = (info?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let inode = info?[.systemFileNumber] as? NSNumber
        size = (info?[.size] as? NSNumber)?.intValue ?? 0
        // The generator replaces atomically, including same-size revisions.
        stamp = "roman-\(Self.version)-\(modified)-\(size)-\(inode?.uint64Value ?? 0)"
    }

    // A scan that has nothing to reload, or only Latin text, never opens this.
    private lazy var forms: [String: String] = {
        guard size > 0, size < 8_000_000,
              let data = try? Data(contentsOf: file), data.count == size,
              let table = try? JSONDecoder().decode(Table.self, from: data),
              table.version == Self.version else { return [:] }
        return table.forms
    }()

    // Same boundaries as romanize.py. Latin accents, smart quotes, dashes,
    // spaces, emoji and code-switched words keep their exact original bytes.
    private static func target(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0...0x02ff, 0x1d00...0x1dbf, 0x1e00...0x1eff, 0x2c60...0x2c7f,
             0xa720...0xa7ff, 0xab30...0xab6f, 0xff21...0xff5a, 0x10780...0x107bf,
             0x1df00...0x1dfff:
            return false
        default:
            switch s.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter:
                return true
            default:
                return false
            }
        }
    }

    private static func mark(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .spacingMark, .nonspacingMark, .enclosingMark: return true
        default: return s.value == 0x200c || s.value == 0x200d || s.value == 0x640 || s.value == 0x30fc
        }
    }

    // Native fallback for a fresh file or an unavailable offline dictionary.
    // ICU loses Gurmukhi tippi and addak. Expand them in the equivalent
    // Devanagari phonetic block before the transform, only for this fallback.
    private static func indic(_ input: String) -> String {
        var value = "", double = false
        for s in input.unicodeScalars {
            switch s.value {
            case 0x0a70: value += "ं"
            case 0x0a71: double = true
            case 0x0a00...0x0a5e:
                guard let letter = Unicode.Scalar(s.value - 0x100) else { continue }
                if double {
                    value.unicodeScalars.append(letter)
                    value += "्"
                    double = false
                }
                value.unicodeScalars.append(letter)
            default: value.unicodeScalars.append(s)
            }
        }
        return value
    }

    private func reading(_ key: String) -> String {
        if let cached = forms[key], !cached.isEmpty, cached.utf8.count <= 1024,
           cached.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
              (48...57).contains($0) || $0 == 39 || $0 == 45 }) { return cached }
        if let cached = fallback[key] { return cached }
        let southAsian = key.unicodeScalars.contains { (0x0900...0x097f).contains($0.value) ||
                                                         (0x0a00...0x0a7f).contains($0.value) }
        let original = southAsian ? Self.indic(key) : key
        var value = original.applyingTransform(.toLatin, reverse: false) ?? original
        if southAsian {
            for (before, after) in [("ś","sh"), ("ṣ","sh"), ("c","ch"), ("ṃ","n"), ("ṁ","n"),
                                    ("ā","aa"), ("ī","i"), ("ū","oo")] {
                value = value.replacingOccurrences(of: before, with: after)
            }
            if value.hasSuffix("a"), !value.hasSuffix("aa"), value.count >= 3,
               let last = original.unicodeScalars.last, (0x0915...0x0939).contains(last.value) {
                value.removeLast()
            }
        }
        value = value.applyingTransform(.stripCombiningMarks, reverse: false) ?? value
        if value.isEmpty || value.unicodeScalars.contains(where: Self.target) { value = key }
        fallback[key] = value
        return value
    }

    func text(_ value: String) -> String {
        guard value.utf8.contains(where: { $0 >= 0xc0 }) else { return value }
        let u = value.unicodeScalars
        guard var start = u.firstIndex(where: Self.target) else { return value }
        var result = String(u[..<start])
        while start < u.endIndex {
            var end = u.index(after: start)
            while end < u.endIndex && (Self.target(u[end]) || Self.mark(u[end])) {
                u.formIndex(after: &end)
            }
            result += reading(String(u[start..<end]).precomposedStringWithCanonicalMapping)
            start = u[end...].firstIndex(where: Self.target) ?? u.endIndex
            result += String(u[end..<start])
        }
        return result
    }

    // Corrections belong to an exact recording. A misspelling in its
    // transcript must never override a valid reading in a different song.
    struct Reading:Decodable {
        let original:[String],reading:[String]
        var valid:Bool {
            (1...16).contains(original.count) && original.count==reading.count &&
            original.allSatisfy{!$0.isEmpty && $0.utf8.count<=256} &&
            reading.allSatisfy{!$0.isEmpty && $0.utf8.count<=96 &&
                $0.rangeOfCharacter(from:.whitespacesAndNewlines.union(.controlCharacters))==nil}
        }
    }
    static func corrections(_ file:URL,size:Int)->[Reading] {
        guard size>0,size<=131072,let data=try? Data(contentsOf:file),data.count==size,
              let entries=try? JSONDecoder().decode([Reading].self,from:data),entries.count<=128
        else{return []}
        return entries.filter(\.valid).sorted{$0.original.count>$1.original.count}
    }

    func display(_ words: [Word],using notes:[Reading]=[]) -> [Word] {
        var result = words
        for (index, item) in words.enumerated() {
            let rendered = text(item.word)
            if rendered != item.word {
                result[index] = Word(word: rendered, start: item.start, end: item.end,
                                     confidence: item.confidence, line: item.line)
            }
        }
        guard !notes.isEmpty else{return result}
        var i=0
        while i<words.count {
            let found=notes.first { note in
                let end=i+note.original.count
                guard end<=words.count,note.original.first==words[i].word else{return false}
                for j in i..<end {
                    if words[j].word != note.original[j-i] {return false}
                    if j>i,words[j].start-words[j-1].end>1 {return false}
                }
                return true
            }
            guard let match=found else{i+=1;continue}
            for replacement in match.reading {
                let original=words[i]
                result[i]=Word(word:replacement,start:original.start,end:original.end,
                               confidence:original.confidence,line:original.line)
                i+=1
            }
        }
        return result
    }
}
