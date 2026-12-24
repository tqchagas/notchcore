import Foundation

public struct LyricsLine: Identifiable, Equatable, Sendable {
    public let id: String
    public let time: TimeInterval
    public let text: String

    public init(id: String? = nil, time: TimeInterval, text: String) {
        self.id = id ?? "\(Int((time * 1000).rounded()))-\(text.prefix(16))"
        self.time = time
        self.text = text
    }
}

public struct TrackLyrics: Equatable, Sendable {
    public let syncedLines: [LyricsLine]
    public let plainLines: [String]
    public let isInstrumental: Bool

    public var hasSyncedLyrics: Bool { !syncedLines.isEmpty }
    public var hasAnyLyrics: Bool { !syncedLines.isEmpty || !plainLines.isEmpty }

    public init(syncedLines: [LyricsLine] = [], plainLines: [String] = [], isInstrumental: Bool = false) {
        self.syncedLines = syncedLines
        self.plainLines = plainLines
        self.isInstrumental = isInstrumental
    }
}

public enum LRCParser {
    private static let timestampRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    }()

    public static func parse(_ lrc: String) -> [LyricsLine] {
        guard let regex = timestampRegex else { return [] }
        var parsed: [LyricsLine] = []

        for rawLine in lrc.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = regex.matches(in: line, options: [], range: fullRange)
            guard !matches.isEmpty else { continue }

            let lastEnd = matches.map { $0.range.location + $0.range.length }.max() ?? 0
            let lyricText = nsLine.substring(from: lastEnd).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyricText.isEmpty else { continue }

            for match in matches {
                guard match.numberOfRanges >= 3,
                      let minRange = Range(match.range(at: 1), in: line),
                      let secRange = Range(match.range(at: 2), in: line),
                      let minutes = Double(line[minRange]),
                      let seconds = Double(line[secRange]) else {
                    continue
                }
                var fraction: Double = 0
                if match.numberOfRanges >= 4,
                   match.range(at: 3).location != NSNotFound,
                   let fracRange = Range(match.range(at: 3), in: line) {
                    let fracStr = String(line[fracRange])
                    if let rawFrac = Double(fracStr) {
                        if fracStr.count == 1 {
                            fraction = rawFrac / 10.0
                        } else if fracStr.count == 2 {
                            fraction = rawFrac / 100.0
                        } else {
                            fraction = rawFrac / 1000.0
                        }
                    }
                }
                let time = minutes * 60.0 + seconds + fraction
                parsed.append(LyricsLine(time: time, text: lyricText))
            }
        }

        return parsed.sorted { $0.time < $1.time }
    }

    public static func activeLineIndex(in lines: [LyricsLine], at position: TimeInterval, leadOffset: TimeInterval = 0.18) -> Int? {
        guard !lines.isEmpty else { return nil }
        let effective = position + leadOffset
        var active: Int?
        for (idx, line) in lines.enumerated() {
            if line.time <= effective {
                active = idx
            } else {
                break
            }
        }
        return active
    }
}

public actor LRCLIBClient {
    private struct LRCLIBRecord: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?
    }

    private var cache: [String: TrackLyrics?] = [:]
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 6
            config.timeoutIntervalForResource = 8
            self.session = URLSession(configuration: config)
        }
    }

    public func fetchLyrics(title: String, artist: String, album: String, duration: Double) async -> TrackLyrics? {
        let cleanTitle = Self.normalizeTitle(title)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }

        let key = "\(cleanArtist.lowercased())|\(cleanTitle.lowercased())"
        if let cached = cache[key] {
            return cached
        }

        if let exact = await fetchExact(title: cleanTitle, artist: cleanArtist, album: album, duration: duration) {
            cache[key] = exact
            return exact
        }

        let searched = await fetchSearch(title: cleanTitle, artist: cleanArtist, duration: duration)
        cache[key] = searched
        return searched
    }

    private func fetchExact(title: String, artist: String, album: String, duration: Double) async -> TrackLyrics? {
        var components = URLComponents(string: "https://lrclib.net/api/get")
        var items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        if !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "album_name", value: album))
        }
        if duration > 1 {
            items.append(URLQueryItem(name: "duration", value: String(Int(round(duration)))))
        }
        components?.queryItems = items
        guard let url = components?.url else { return nil }

        var req = URLRequest(url: url)
        req.setValue("NotchCore/1.1 (macOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let record = try? JSONDecoder().decode(LRCLIBRecord.self, from: data) else {
            return nil
        }
        return Self.convert(record)
    }

    private func fetchSearch(title: String, artist: String, duration: Double) async -> TrackLyrics? {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        let query = artist.isEmpty ? title : "\(title) \(artist)"
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { return nil }

        var req = URLRequest(url: url)
        req.setValue("NotchCore/1.1 (macOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let records = try? JSONDecoder().decode([LRCLIBRecord].self, from: data),
              !records.isEmpty else {
            return nil
        }

        let sorted = records.sorted { lhs, rhs in
            let lSynced = (lhs.syncedLyrics?.isEmpty == false) ? 1 : 0
            let rSynced = (rhs.syncedLyrics?.isEmpty == false) ? 1 : 0
            if lSynced != rSynced { return lSynced > rSynced }
            if duration > 1, let ld = lhs.duration, let rd = rhs.duration {
                return abs(ld - duration) < abs(rd - duration)
            }
            return false
        }
        for rec in sorted {
            if let converted = Self.convert(rec), converted.hasAnyLyrics || converted.isInstrumental {
                return converted
            }
        }
        return nil
    }

    private static func convert(_ record: LRCLIBRecord) -> TrackLyrics? {
        let synced = record.syncedLyrics.map(LRCParser.parse) ?? []
        let plain = (record.plainLyrics ?? "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let instrumental = record.instrumental ?? false
        guard !synced.isEmpty || !plain.isEmpty || instrumental else { return nil }
        return TrackLyrics(syncedLines: synced, plainLines: plain, isInstrumental: instrumental)
    }

    private static func normalizeTitle(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip common remaster/feat suffixes that hurt exact LRCLIB matches
        if let range = s.range(of: #"\s*\((?:feat\.|ft\.|remaster|deluxe|radio edit)[^)]*\)"#, options: [.regularExpression, .caseInsensitive]) {
            s.removeSubrange(range)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
