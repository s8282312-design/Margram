import Foundation

struct AyuLyricWord: Equatable {
    let text: String
    let start: Double
    let end: Double
    var joinsNext: Bool = false
}

struct AyuLyricLine: Equatable {
    let start: Double
    let end: Double
    let words: [AyuLyricWord]
    let isInterlude: Bool
    var background: [AyuLyricWord] = []
    var isOpposite: Bool = false

    var text: String {
        var result = ""
        for word in self.words {
            result += word.text
            if !word.joinsNext {
                result += " "
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }
}

struct AyuLyricsCredit: Equatable {
    let name: String
    let url: String?
}

struct AyuLyricsAttribution: Equatable {
    let provider: String
    let uploader: AyuLyricsCredit?
    let maker: AyuLyricsCredit?
}

struct AyuLyrics: Equatable {
    let lines: [AyuLyricLine]
    let isSynced: Bool
    let hasWordTiming: Bool
    let source: String
    var attribution: AyuLyricsAttribution? = nil

    func lineIndex(at time: Double) -> Int? {
        guard self.isSynced, !self.lines.isEmpty else {
            return nil
        }
        var low = 0
        var high = self.lines.count - 1
        var result: Int?
        while low <= high {
            let mid = (low + high) / 2
            if self.lines[mid].start <= time {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        guard let index = result else {
            return nil
        }
        let line = self.lines[index]
        if line.isInterlude && time >= line.end {
            return nil
        }
        return index
    }
}

extension AyuLyricWord {
    func retimed(by factor: Double) -> AyuLyricWord {
        var word = AyuLyricWord(text: self.text, start: self.start * factor, end: self.end * factor)
        word.joinsNext = self.joinsNext
        return word
    }
}

extension AyuLyricLine {
    func retimed(by factor: Double) -> AyuLyricLine {
        var line = AyuLyricLine(start: self.start * factor, end: self.end * factor, words: self.words.map { $0.retimed(by: factor) }, isInterlude: self.isInterlude)
        line.background = self.background.map { $0.retimed(by: factor) }
        line.isOpposite = self.isOpposite
        return line
    }
}

extension AyuLyrics {
    func retimed(by factor: Double) -> AyuLyrics {
        guard self.isSynced, factor.isFinite, factor > 0.0, abs(factor - 1.0) > 0.001 else {
            return self
        }
        var lyrics = AyuLyrics(lines: self.lines.map { $0.retimed(by: factor) }, isSynced: self.isSynced, hasWordTiming: self.hasWordTiming, source: self.source)
        lyrics.attribution = self.attribution
        return lyrics
    }
}

enum AyuLyricsTempo {
    private static let hintPattern = "(sped|speed)[\\s-]*up|spedup|slowed|nightcore|daycore|reverb|super\\s*slowed|ускор|замедл|спид\\s*ап|слоуд"

    static func hasSpeedHint(_ text: String) -> Bool {
        return text.range(of: AyuLyricsTempo.hintPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func cleanTitle(_ title: String) -> String {
        var text = title
        let patterns = [
            "\\s*[\\(\\[][^\\)\\]]*(" + AyuLyricsTempo.hintPattern + ")[^\\)\\]]*[\\)\\]]",
            "\\s+[-–—|]\\s*[^-–—|]*(" + AyuLyricsTempo.hintPattern + ").*$",
            "\\s+(" + AyuLyricsTempo.hintPattern + ")(\\s*(\\+|and|&)\\s*(reverb|slowed))?\\s*$"
        ]
        for pattern in patterns {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? title : trimmed
    }

    static func isPlausible(source: Double, audio: Double) -> Bool {
        guard source > 1.0, audio > 1.0 else {
            return true
        }
        let ratio = audio / source
        return ratio >= 0.62 && ratio <= 1.6
    }

    static func factor(sourceDuration: Double?, audioDuration: Double, lastLineEnd: Double, hinted: Bool) -> Double {
        guard let source = sourceDuration, source > 1.0, audioDuration > 1.0 else {
            return 1.0
        }
        let ratio = audioDuration / source
        guard ratio >= 0.62 && ratio <= 1.6 else {
            return 1.0
        }
        let difference = abs(ratio - 1.0)
        if hinted {
            return difference >= 0.015 ? ratio : 1.0
        }
        if difference < 0.07 || (ratio > 1.0 && difference < 0.12) {
            return 1.0
        }
        if ratio < 1.0 && lastLineEnd > 0.0 && lastLineEnd <= audioDuration + 1.0 {
            return 1.0
        }
        return ratio
    }
}

enum AyuLyricsParser {
    static func parseTimestamp(_ value: Substring) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else {
            return nil
        }
        guard let minutes = Double(parts[0]), minutes >= 0.0 else {
            return nil
        }
        if parts.count == 3 {
            guard let seconds = Double(parts[1]), let fraction = Double("0." + parts[2]) else {
                return nil
            }
            return minutes * 60.0 + seconds + fraction
        }
        guard let seconds = Double(parts[1].replacingOccurrences(of: ",", with: ".")) else {
            return nil
        }
        return minutes * 60.0 + seconds
    }

    private static func splitWords(_ text: String) -> [String] {
        return text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init).filter { !$0.isEmpty }
    }

    static func syllableCount(_ text: String) -> Int {
        let vowels = Set("aeiouyаеёиоуыэюяіїєáéíóúàèìòùâêîôûäëïöüæøåœ".unicodeScalars)
        var total = 0
        for token in self.splitWords(text.lowercased()) {
            var count = 0
            var previousVowel = false
            var ideographs = 0
            for scalar in token.unicodeScalars {
                if (0x3040 ... 0x30FF).contains(scalar.value) || (0x4E00 ... 0x9FFF).contains(scalar.value) || (0xAC00 ... 0xD7AF).contains(scalar.value) {
                    ideographs += 1
                    previousVowel = false
                    continue
                }
                let isVowel = vowels.contains(scalar)
                if isVowel && !previousVowel {
                    count += 1
                }
                previousVowel = isVowel
            }
            let hasLetters = token.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) })
            total += max(hasLetters ? 1 : 0, count + ideographs)
        }
        return total
    }

    static func naturalDuration(_ text: String) -> Double {
        let syllables = Double(self.syllableCount(text))
        let words = Double(self.splitWords(text).count)
        return min(9.0, max(1.1, syllables * 0.24 + words * 0.04 + 0.45))
    }

    static func estimateWords(_ text: String, start: Double, end: Double) -> [AyuLyricWord] {
        let tokens = self.splitWords(text)
        guard !tokens.isEmpty else {
            return []
        }
        let weights = tokens.map { token -> Double in
            let letters = token.unicodeScalars.filter { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) }.count
            let syllables = self.syllableCount(token)
            return Double(max(1, syllables)) * 1.6 + Double(max(1, letters)) * 0.18 + 0.5
        }
        let total = weights.reduce(0.0, +)
        let span = max(0.2, end - start)
        var cursor = start
        var words: [AyuLyricWord] = []
        for (index, token) in tokens.enumerated() {
            let length = span * weights[index] / total
            let wordEnd = index == tokens.count - 1 ? end : cursor + length
            words.append(AyuLyricWord(text: token, start: cursor, end: wordEnd))
            cursor = wordEnd
        }
        return words
    }

    private static func parseEnhanced(_ body: String, lineStart: Double, lineEnd: Double) -> [AyuLyricWord]? {
        guard body.contains("<") else {
            return nil
        }
        var segments: [(time: Double, text: String)] = []
        var leading = ""
        var current: (time: Double, text: String)?
        var index = body.startIndex
        while index < body.endIndex {
            let character = body[index]
            if character == "<", let close = body[index...].firstIndex(of: ">"), let time = self.parseTimestamp(body[body.index(after: index) ..< close]) {
                if let value = current {
                    segments.append(value)
                }
                current = (time, "")
                index = body.index(after: close)
                continue
            }
            if current != nil {
                current?.text.append(character)
            } else {
                leading.append(character)
            }
            index = body.index(after: index)
        }
        if let value = current {
            segments.append(value)
        }
        guard !segments.isEmpty else {
            return nil
        }
        if !leading.trimmingCharacters(in: .whitespaces).isEmpty {
            segments.insert((lineStart, leading), at: 0)
        }
        var words: [AyuLyricWord] = []
        var pending = ""
        var pendingStart: Double?
        for (segmentIndex, segment) in segments.enumerated() {
            let segmentEnd = segmentIndex + 1 < segments.count ? segments[segmentIndex + 1].time : max(segment.time + 0.3, lineEnd)
            let text = segment.text
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                if !pending.isEmpty, let start = pendingStart {
                    words.append(AyuLyricWord(text: pending, start: start, end: segment.time))
                    pending = ""
                    pendingStart = nil
                }
                continue
            }
            let startsWithSpace = text.first == " "
            let endsWithSpace = text.last == " "
            let tokens = self.splitWords(text)
            if startsWithSpace, !pending.isEmpty, let start = pendingStart {
                words.append(AyuLyricWord(text: pending, start: start, end: segment.time))
                pending = ""
                pendingStart = nil
            }
            let estimated = self.estimateWords(tokens.joined(separator: " "), start: segment.time, end: segmentEnd)
            for (tokenIndex, word) in estimated.enumerated() {
                let isLast = tokenIndex == estimated.count - 1
                if tokenIndex == 0 && !pending.isEmpty {
                    pending += word.text
                    if !isLast || endsWithSpace {
                        words.append(AyuLyricWord(text: pending, start: pendingStart ?? word.start, end: word.end))
                        pending = ""
                        pendingStart = nil
                    }
                    continue
                }
                if isLast && !endsWithSpace {
                    pending = word.text
                    pendingStart = word.start
                } else {
                    words.append(word)
                }
            }
        }
        if !pending.isEmpty, let start = pendingStart {
            words.append(AyuLyricWord(text: pending, start: start, end: max(start + 0.2, lineEnd)))
        }
        return words.isEmpty ? nil : words
    }

    static func parseLRC(_ text: String, duration: Double) -> (lines: [AyuLyricLine], hasWordTiming: Bool)? {
        var offset = 0.0
        var entries: [(time: Double, body: String)] = []
        for rawLine in text.components(separatedBy: .newlines) {
            var rest = Substring(rawLine.trimmingCharacters(in: .whitespaces))
            var times: [Double] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex) ..< close]
                if let time = self.parseTimestamp(tag) {
                    times.append(time)
                } else if tag.lowercased().hasPrefix("offset:"), let value = Double(tag.dropFirst(7).trimmingCharacters(in: .whitespaces)) {
                    offset = value / 1000.0
                }
                rest = rest[rest.index(after: close)...]
            }
            for time in times {
                entries.append((max(0.0, time - offset), String(rest)))
            }
        }
        guard entries.count >= 2 else {
            return nil
        }
        entries.sort(by: { $0.time < $1.time })
        let songEnd = max(duration, (entries.last?.time ?? 0.0) + 4.0)
        var lines: [AyuLyricLine] = []
        var hasWordTiming = false
        if let first = entries.first(where: { !$0.body.trimmingCharacters(in: .whitespaces).isEmpty }), first.time >= 4.5 {
            lines.append(AyuLyricLine(start: 0.6, end: first.time - 0.2, words: [], isInterlude: true))
        }
        for index in 0 ..< entries.count {
            let entry = entries[index]
            let body = entry.body.trimmingCharacters(in: .whitespaces)
            let nextStart = index + 1 < entries.count ? entries[index + 1].time : songEnd
            if body.isEmpty {
                if nextStart - entry.time >= 4.5 && index + 1 < entries.count {
                    lines.append(AyuLyricLine(start: entry.time, end: nextStart - 0.2, words: [], isInterlude: true))
                }
                continue
            }
            let plainBody = body.replacingOccurrences(of: "<[0-9:.,]+>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            let natural = self.naturalDuration(plainBody) * 1.25
            let gap = nextStart - entry.time
            var lineEnd = gap > natural + 0.6 ? entry.time + natural : nextStart
            var words: [AyuLyricWord]
            if let enhanced = self.parseEnhanced(body, lineStart: entry.time, lineEnd: nextStart) {
                words = enhanced
                hasWordTiming = true
                if let last = enhanced.last {
                    lineEnd = min(nextStart, max(last.end, entry.time + 0.3))
                }
            } else {
                words = self.estimateWords(plainBody, start: entry.time, end: lineEnd)
            }
            if words.isEmpty {
                continue
            }
            if let last = words.last, last.end > lineEnd {
                words[words.count - 1] = AyuLyricWord(text: last.text, start: last.start, end: lineEnd)
            }
            lines.append(AyuLyricLine(start: entry.time, end: lineEnd, words: words, isInterlude: false))
            if index + 1 < entries.count, nextStart - lineEnd >= 4.5, !entries[index + 1].body.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.append(AyuLyricLine(start: lineEnd + 0.1, end: nextStart - 0.2, words: [], isInterlude: true))
            }
        }
        guard lines.contains(where: { !$0.isInterlude }) else {
            return nil
        }
        return (lines, hasWordTiming)
    }

    static func parsePlain(_ text: String) -> [AyuLyricLine] {
        var lines: [AyuLyricLine] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let body = rawLine.replacingOccurrences(of: "\\[[0-9:.,]+\\]", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if body.isEmpty {
                continue
            }
            let words = self.splitWords(body).map { AyuLyricWord(text: $0, start: 0.0, end: 0.0) }
            lines.append(AyuLyricLine(start: 0.0, end: 0.0, words: words, isInterlude: false))
        }
        return lines
    }
}

enum AyuSpicyLyricsParser {
    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double {
            return value
        }
        if let value = value as? Int {
            return Double(value)
        }
        if let value = value as? NSNumber {
            return value.doubleValue
        }
        return nil
    }

    private static func syllables(_ group: [String: Any]?) -> [AyuLyricWord] {
        guard let items = group?["Syllables"] as? [[String: Any]] else {
            return []
        }
        var result: [AyuLyricWord] = []
        for item in items {
            guard let text = item["Text"] as? String, !text.isEmpty, let start = self.number(item["StartTime"]) else {
                continue
            }
            let end = max(start + 0.05, self.number(item["EndTime"]) ?? start + 0.3)
            result.append(AyuLyricWord(text: text, start: start, end: end, joinsNext: (item["IsPartOfWord"] as? Bool) ?? false))
        }
        if !result.isEmpty {
            result[result.count - 1].joinsNext = false
        }
        return result
    }

    private static func credit(_ value: Any?) -> AyuLyricsCredit? {
        guard let dict = value as? [String: Any], let name = dict["username"] as? String, !name.isEmpty else {
            return nil
        }
        return AyuLyricsCredit(name: name, url: dict["url"] as? String)
    }

    static func attribution(_ body: [String: Any]) -> AyuLyricsAttribution {
        let source = body["source"] as? String ?? ""
        switch source {
        case "apple_music":
            return AyuLyricsAttribution(provider: "Apple Music \u{00B7} Spicy Lyrics", uploader: nil, maker: nil)
        case "spotify":
            return AyuLyricsAttribution(provider: "Spotify \u{00B7} Spicy Lyrics", uploader: nil, maker: nil)
        default:
            let upload = body["UploadAttribution"] as? [String: Any]
            return AyuLyricsAttribution(provider: "Spicy Lyrics", uploader: self.credit(upload?["Uploader"]), maker: self.credit(upload?["Maker"]))
        }
    }

    private static func withInterludes(_ lines: [AyuLyricLine], duration: Double) -> [AyuLyricLine] {
        var result: [AyuLyricLine] = []
        if let first = lines.first, first.start >= 4.5 {
            result.append(AyuLyricLine(start: 0.6, end: first.start - 0.2, words: [], isInterlude: true))
        }
        for (index, line) in lines.enumerated() {
            result.append(line)
            if index + 1 < lines.count {
                let next = lines[index + 1]
                if next.start - line.end >= 4.5 {
                    result.append(AyuLyricLine(start: line.end + 0.1, end: next.start - 0.2, words: [], isInterlude: true))
                }
            }
        }
        return result
    }

    static func parse(_ body: [String: Any], duration: Double) -> AyuLyrics? {
        let type = body["Type"] as? String ?? ""
        let attribution = self.attribution(body)
        let source = attribution.provider
        if type == "Static" {
            guard let items = body["Lines"] as? [[String: Any]] else {
                return nil
            }
            let text = items.compactMap { $0["Text"] as? String }.joined(separator: "\n")
            let lines = AyuLyricsParser.parsePlain(text)
            if lines.isEmpty {
                return nil
            }
            return AyuLyrics(lines: lines, isSynced: false, hasWordTiming: false, source: source, attribution: attribution)
        }
        guard let content = body["Content"] as? [[String: Any]] else {
            return nil
        }
        var lines: [AyuLyricLine] = []
        if type == "Syllable" {
            for item in content {
                let lead = item["Lead"] as? [String: Any]
                let words = self.syllables(lead)
                if words.isEmpty {
                    continue
                }
                var background: [AyuLyricWord] = []
                if let groups = item["Background"] as? [[String: Any]] {
                    for group in groups {
                        background.append(contentsOf: self.syllables(group))
                    }
                }
                let start = min(self.number(lead?["StartTime"]) ?? words[0].start, words[0].start)
                var end = max(self.number(lead?["EndTime"]) ?? 0.0, words.last?.end ?? start + 0.5)
                if let last = background.last {
                    end = max(end, last.end)
                }
                var line = AyuLyricLine(start: start, end: end, words: words, isInterlude: false)
                line.background = background
                line.isOpposite = (item["OppositeAligned"] as? Bool) ?? false
                lines.append(line)
            }
        } else {
            for item in content {
                guard let text = item["Text"] as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty, let start = self.number(item["StartTime"]) else {
                    continue
                }
                let end = max(start + 0.3, self.number(item["EndTime"]) ?? start + 3.0)
                let words = AyuLyricsParser.estimateWords(text, start: start, end: end)
                if words.isEmpty {
                    continue
                }
                var line = AyuLyricLine(start: start, end: end, words: words, isInterlude: false)
                line.isOpposite = (item["OppositeAligned"] as? Bool) ?? false
                lines.append(line)
            }
        }
        lines.sort(by: { $0.start < $1.start })
        if lines.isEmpty {
            return nil
        }
        return AyuLyrics(lines: self.withInterludes(lines, duration: duration), isSynced: true, hasWordTiming: type == "Syllable", source: source, attribution: attribution)
    }
}
