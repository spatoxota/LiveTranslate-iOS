import Foundation

enum ProbeError: LocalizedError {
    case group, badData, expired, busy
    var errorDescription: String? {
        switch self {
        case .group: return "Общая группа недоступна. Проверь подпись приложения и расширения."
        case .badData: return "Данные проверки недоступны или не соответствуют формату."
        case .expired: return "Открой приложение и подготовь новую проверку."
        case .busy: return "Сначала останови предыдущую трансляцию в Пункте управления."
        }
    }
}

enum ProbePhase: String, Codable { case active, paused, stopped }
enum AudioMark: String, Codable {
    case absent, quiet, signal, unknown
    var label: String {
        switch self {
        case .absent: return "нет буферов"
        case .quiet: return "ниже порога"
        case .signal: return "есть сигнал"
        case .unknown: return "формат не измерен"
        }
    }
}

// Both processes see the same monotonic clock. The host arms a new private test
// session explicitly; the extension can never invent a run or host credentials.
struct ProbeArm: Codable {
    static let version = 1
    let version: Int
    let id: UUID
    let issued: Double
    init(now: Double) { version = Self.version; id = UUID(); issued = now }
    func isFresh(at t: Double) -> Bool {
        version == Self.version && issued.isFinite && (0...120).contains(t - issued)
    }
}

struct ProbePulse: Codable {
    let version: Int
    let id: UUID
    let tick: Int
    let sent: Double
    let phase: ProbePhase
    let video: Int
    let audio: Int
    let lastVideo: Double?
    let lastAudio: Double?
    let lastVideoPTS: Double?
    let lastAudioPTS: Double?
    let audioMark: AudioMark
    let signalWindows: Int
    func isFrom(_ arm: ProbeArm, now: Double) -> Bool {
        version == ProbeArm.version && id == arm.id && tick > 0 && sent.isFinite &&
        sent >= arm.issued && sent <= now + 0.25 && video >= 0 && audio >= 0 && signalWindows >= 0
    }
}

final class ProbeStore {
    static let groupBase = "group.org.spatoxota.LiveTranslateProbe"
    static let freshness = 3.0
    static var now: Double { ProcessInfo.processInfo.systemUptime }
    private let root: URL
    private let fs = FileManager.default

    static func isProbeGroup(_ id: String) -> Bool {
        if id == groupBase { return true }
        let prefix = groupBase + "."
        guard id.hasPrefix(prefix) else { return false }
        let suffix = id.dropFirst(prefix.count).utf8
        return suffix.count == 10 && suffix.allSatisfy {
            (65...90).contains($0) || (48...57).contains($0)
        }
    }

    init(bundle: Bundle = .main) throws {
        // AltStore may rewrite BOTH bundle identifiers and the group identifier.
        // Use only the group's exact original or the documented Team-ID suffix,
        // never any other access group. If rewritten metadata is broken, fail closed.
        let base = bundle.object(forInfoDictionaryKey: "ProbeAppGroup") as? String
        guard base == Self.groupBase else { throw ProbeError.group }
        let chosen: String
        if let groups = bundle.object(forInfoDictionaryKey: "ALTAppGroups") {
            guard let ids = groups as? [String] else { throw ProbeError.group }
            let matches = Set(ids.filter(Self.isProbeGroup))
            guard matches.count == 1, let id = matches.first else { throw ProbeError.group }
            chosen = id
        } else { chosen = Self.groupBase }
        guard let container = fs.containerURL(forSecurityApplicationGroupIdentifier: chosen) else {
            throw ProbeError.group
        }
        var dir = container.appendingPathComponent("LiveProbeP0", isDirectory: true)
        try fs.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.complete])
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try dir.setResourceValues(options)
        root = dir
    }

    private var armURL: URL { root.appendingPathComponent("arm.json") }
    private var pulseURL: URL { root.appendingPathComponent("pulse.json") }
    private func read<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let d = try handle.read(upToCount: 4097), d.count <= 4096, !d.isEmpty else {
            throw ProbeError.badData
        }
        return try JSONDecoder().decode(type, from: d)
    }
    private func write<T: Encodable>(_ value: T, _ url: URL) throws {
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= 4096 else { throw ProbeError.badData }
        try bytes.write(to: url, options: [.atomic, .completeFileProtection])
    }
    func arm() throws -> ProbeArm { try read(ProbeArm.self, armURL) }
    func pulse() throws -> ProbePulse { try read(ProbePulse.self, pulseURL) }
    func publish(_ pulse: ProbePulse) throws { try write(pulse, pulseURL) }
    func prepare() throws -> ProbeArm {
        let now = Self.now
        if let old = try? arm(), let p = try? pulse(), p.isFrom(old, now: now),
           p.phase != .stopped, now - p.sent <= Self.freshness { throw ProbeError.busy }
        let a = ProbeArm(now: now)
        try write(a, armURL)
        return a
    }
    // Only the host removes a completed run; never remove a different generation.
    func clearFinished(_ a: ProbeArm) {
        guard let current = try? arm(), current.id == a.id,
              let p = try? pulse(), p.id == a.id, p.phase == .stopped else { return }
        try? fs.removeItem(at: pulseURL)
        try? fs.removeItem(at: armURL)
    }
}
