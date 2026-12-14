import Foundation

/// A product's `releases.json` on software.guldfisklabs.com: its releases, newest first, each with a download per
/// platform (`macos`, `windows`, `android`, `ios`). Reading is lenient, as the feed's readers must be: unknown fields
/// are ignored, optional ones may be missing or of the wrong type, and a release without a version is left out.
public struct ReleaseFeed: Decodable, Equatable, Sendable {
    /// The product page, for when a release has no download of its own.
    public var page: URL?
    public var releases: [Release]

    public struct Release: Decodable, Equatable, Sendable {
        public var version: String
        public var beta: Bool
        public var title: String?
        /// What is new, one plain-text line per entry.
        public var notes: [String]
        public var platforms: [String: Download]

        public init(version: String, beta: Bool = false, title: String? = nil, notes: [String] = [], platforms: [String: Download] = [:]) {
            self.version = version
            self.beta = beta
            self.title = title
            self.notes = notes
            self.platforms = platforms
        }

        enum CodingKeys: String, CodingKey { case version, beta, title, notes, platforms }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(String.self, forKey: .version).trimmingCharacters(in: .whitespaces)
            beta = (try? c.decodeIfPresent(Bool.self, forKey: .beta)) ?? false
            title = (try? c.decodeIfPresent(String.self, forKey: .title)).flatMap(ReleaseFeed.nonEmpty)
            notes = (try? c.decodeIfPresent([Lenient<String>].self, forKey: .notes))?
                .compactMap { $0.value.flatMap(ReleaseFeed.nonEmpty) } ?? []
            platforms = (try? c.decodeIfPresent([String: Lenient<Download>].self, forKey: .platforms))?
                .compactMapValues(\.value) ?? [:]
        }
    }

    /// One platform's download. A platform may have a store link instead of, or as well as, a file to download.
    public struct Download: Decodable, Equatable, Sendable {
        public var url: URL?
        public var store: URL?
        /// The file's SHA-256, lower-case hex: the app checks a download against it before it opens it. Anything but
        /// 64 hex digits counts as none.
        public var sha256: String?
        public var size: Int?

        public init(url: URL? = nil, store: URL? = nil, sha256: String? = nil, size: Int? = nil) {
            self.url = url
            self.store = store
            self.sha256 = sha256.flatMap(ReleaseFeed.sha256)
            self.size = size
        }

        enum CodingKeys: String, CodingKey { case url, store, sha256, size }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = ReleaseFeed.webURL(try? c.decodeIfPresent(String.self, forKey: .url))
            store = ReleaseFeed.webURL(try? c.decodeIfPresent(String.self, forKey: .store))
            sha256 = (try? c.decodeIfPresent(String.self, forKey: .sha256)).flatMap(ReleaseFeed.sha256)
            size = (try? c.decodeIfPresent(Int.self, forKey: .size)).flatMap { $0 > 0 ? $0 : nil }
        }
    }

    public init(page: URL? = nil, releases: [Release]) {
        self.page = page
        self.releases = releases
    }

    enum CodingKeys: String, CodingKey { case page, releases }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        page = ReleaseFeed.webURL(try? c.decodeIfPresent(String.self, forKey: .page))
        releases = try c.decode([Lenient<Release>].self, forKey: .releases).compactMap(\.value)
    }

    public static func decode(_ data: Data) throws -> ReleaseFeed {
        try JSONDecoder().decode(ReleaseFeed.self, from: data)
    }

    /// The newest release for `platform`: the highest version that ships on it, whatever order the feed lists them in.
    public func newest(for platform: String) -> Release? {
        releases(for: platform).first?.release
    }

    /// The releases for `platform` newer than `version`, newest first, one per version.
    public func releases(for platform: String, newerThan version: AppVersion) -> [Release] {
        releases(for: platform).filter { $0.version > version }.map(\.release)
    }

    private func releases(for platform: String) -> [(release: Release, version: AppVersion)] {
        var seen: Set<AppVersion> = []
        return releases.compactMap { r -> (release: Release, version: AppVersion)? in
            guard r.platforms[platform] != nil, let v = AppVersion(r.version), seen.insert(v).inserted else { return nil }
            return (r, v)
        }
        .sorted { $0.version > $1.version }
    }

    static func sha256(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        return t.count == 64 && t.allSatisfy(\.isHexDigit) ? t : nil
    }

    static func nonEmpty(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// Only web links: a download is opened in the browser.
    static func webURL(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }
}

/// Decodes `T`, or nothing when that value can't be read, so one bad element doesn't fail the whole list.
private struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// A dotted version number such as `0.1.0` or `1.2`. Missing parts count as 0, so `1.2` and `1.2.0` are the same
/// version, and each part compares as a number, so `0.10.0` is newer than `0.9.9`.
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let parts: [Int]
    public let description: String

    public init?(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespaces)
        var parts: [Int] = []
        for piece in t.split(separator: ".", omittingEmptySubsequences: false) {
            guard !piece.isEmpty, piece.allSatisfy({ ("0"..."9").contains($0) }), let n = Int(piece) else { return nil }
            parts.append(n)
        }
        guard !parts.isEmpty else { return nil }
        self.parts = parts
        description = t
    }

    private var significant: ArraySlice<Int> {
        let end = parts.lastIndex { $0 != 0 }.map { $0 + 1 } ?? 0
        return parts[..<end]
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { a.significant == b.significant }

    public func hash(into hasher: inout Hasher) { hasher.combine(Array(significant)) }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }
}

/// What an update check offers: the newest release for this platform, when it is newer than the running app.
public struct UpdateOffer: Equatable, Sendable, Identifiable {
    /// The running app's version, as it gives it.
    public let running: String
    /// Every release newer than the running app, newest first. Never empty; the first is the one offered.
    public let releases: [ReleaseFeed.Release]
    /// The offered release's download for the platform, or the product page when it has none.
    public let downloadURL: URL?
    /// The download's SHA-256 from the feed. With one, the app downloads the file itself and checks it before opening
    /// it; without one, the download opens in the browser.
    public let sha256: String?

    public var newest: ReleaseFeed.Release { releases[0] }
    public var id: String { newest.version }

    /// The newest release for `platform` in `feed`, with the ones between it and `running`; nil when nothing is newer.
    public init?(feed: ReleaseFeed, running: AppVersion, platform: String) {
        let newer = feed.releases(for: platform, newerThan: running)
        guard let newest = newer.first else { return nil }
        self.running = running.description
        releases = newer
        let download = newest.platforms[platform]
        downloadURL = download?.url ?? feed.page
        sha256 = download?.url != nil ? download?.sha256 : nil
    }

    /// The downloaded file's name: the last part of the download's address.
    public var fileName: String {
        let last = downloadURL?.lastPathComponent ?? ""
        return last.isEmpty || last == "/" ? "MindWheel-\(newest.version).dmg" : last
    }

    /// The user chose Skip This Version for this release (`skipped` is what they skipped), so the check at launch
    /// stays quiet about it. A newer release than the skipped one is offered again.
    public func isSkipped(_ skipped: String?) -> Bool {
        guard let skipped, let s = AppVersion(skipped), let v = AppVersion(newest.version) else { return false }
        return s == v
    }
}

/// Why an update check failed, in words for the person who asked for it.
public enum UpdateCheckFailure: Error, Equatable, Sendable {
    case offline
    case unreachable(host: String)
    case httpStatus(Int, host: String)
    case unreadable(host: String)
    /// The running app has no version to compare, as when it runs from `swift run`.
    case noVersion

    /// What went wrong asking `host`: a network error, or anything else, which means the answer couldn't be read.
    public init(_ error: Error, host: String) {
        if let failure = error as? UpdateCheckFailure {
            self = failure
            return
        }
        guard let urlError = error as? URLError else {
            self = .unreadable(host: host)
            return
        }
        switch urlError.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: self = .offline
        case .badServerResponse, .cannotDecodeContentData, .cannotDecodeRawData, .cannotParseResponse, .zeroByteResource:
            self = .unreadable(host: host)
        default: self = .unreachable(host: host)
        }
    }

    public var message: String {
        switch self {
        case .offline: "This Mac isn't connected to the internet."
        case .unreachable(let host): "MindWheel couldn't reach \(host)."
        case .httpStatus(404, let host): "\(host) has no update information for MindWheel (HTTP 404)."
        case .httpStatus(let code, let host): "\(host) answered with an error (HTTP \(code))."
        case .unreadable(let host): "The update information from \(host) couldn't be read."
        case .noVersion: "This build of MindWheel has no version number to compare."
        }
    }
}

public enum UpdateCheck {
    public static let feedURL = URL(string: "https://software.guldfisklabs.com/mindwheel/releases.json")!
    public static let productPage = URL(string: "https://software.guldfisklabs.com/mindwheel/")!
    /// A team that builds MindWheel itself can point it at its own static `releases.json` (Settings → About).
    public static let customFeedKey = "updateFeedURL"

    /// The feed to read: the one the user set, when it is a web address, else MindWheel's own.
    public static func feed(custom: String?) -> URL {
        ReleaseFeed.webURL(custom) ?? feedURL
    }

    /// Whether a downloaded file is the one the feed describes.
    public static func matches(file: URL, sha256 expected: String) -> Bool {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return Digest.sha256Hex(data) == expected.lowercased()
    }

    /// Where a download goes in `folder`: its own name, or "name 2.dmg" and so on when that is taken.
    public static func destination(for name: String, in folder: URL, exists: (String) -> Bool = FileManager.default.fileExists) -> URL {
        let first = folder.appendingPathComponent(name)
        guard exists(first.path) else { return first }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for n in 2...999 {
            let candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            if !exists(candidate.path) { return candidate }
        }
        return folder.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : ".\(ext)"))
    }

    /// A plain User-Agent: the app and its version, nothing about the person or the Mac.
    public static func userAgent(version: String?) -> String {
        "MindWheel/\(version.flatMap(ReleaseFeed.nonEmpty) ?? "0")"
    }
}
