import Foundation
import ERideDomain

/// Thread-safe ring-buffered diagnostic logger with case-insensitive secret registration and regex redaction.
public final class AppLogger: RideLoggerProtocol, @unchecked Sendable {
    public static let shared = AppLogger()

    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let timestamp: Date
        public let category: String
        public let message: String

        public init(id: UUID = UUID(), timestamp: Date = Date(), category: String, message: String) {
            self.id = id
            self.timestamp = timestamp
            self.category = category
            self.message = message
        }
    }

    public var onEntriesUpdated: (@Sendable ([Entry]) -> Void)? {
        get { lock.withLock { _onEntriesUpdated } }
        set { lock.withLock { _onEntriesUpdated = newValue } }
    }

    public var recentEntries: [Entry] {
        lock.withLock { Array(entries.suffix(120)) }
    }

    public var allEntries: [Entry] {
        lock.withLock { entries }
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private let maxCount: Int
    private var sensitiveTokens: [String] = []
    private var _onEntriesUpdated: (@Sendable ([Entry]) -> Void)?
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static let secretKeyPattern = #"(?:[A-Za-z0-9_]*(?:sn(?:_?hex)?|pwd(?:_?hex)?|auth_?param(?:_?hex)?|key1|api_?key|api_?secret|secret|password|token)|(?:[A-Za-z0-9_]*_)?(?:pass|bearer))"#
    private static let secretAssignmentPrefix = #"(?:""# + secretKeyPattern + #""\s*:|'"# + secretKeyPattern + #"'\s*:|(?<![A-Za-z0-9_])"# + secretKeyPattern + #"\s*[:=])"#

    private static let urlKeyRegex = try? NSRegularExpression(
        pattern: #"([?&](?:[A-Za-z0-9_]*_)?key=)(?!\[REDACTED(?:_KEY|_HEX)?\](?:&|\s|$))([^&\s]+)"#,
        options: .caseInsensitive
    )
    private static let bearerRegex = try? NSRegularExpression(
        pattern: #"((?:Authorization\s*:\s*)?Bearer\s+)(?!\[REDACTED(?:_KEY|_HEX)?\](?:$|[\s,;"'\)\]\}]))([^\s,;"'\)\}\]]+)"#,
        options: .caseInsensitive
    )
    private static let doubleQuotedKeyValueRegex = try? NSRegularExpression(
        pattern: #"("# + secretAssignmentPrefix + #"\s*)"(?!\[REDACTED(?:_KEY|_HEX)?\]")((?:\\.|[^"\\\r\n])+)""#,
        options: .caseInsensitive
    )
    private static let singleQuotedKeyValueRegex = try? NSRegularExpression(
        pattern: #"("# + secretAssignmentPrefix + #"\s*)'(?!\[REDACTED(?:_KEY|_HEX)?\]')((?:\\.|[^'\\\r\n])+)'"#,
        options: .caseInsensitive
    )
    private static let unterminatedDoubleQuotedKeyValueRegex = try? NSRegularExpression(
        pattern: #"("# + secretAssignmentPrefix + #"\s*)"(?!\[REDACTED(?:_KEY|_HEX)?\]$)((?:\\.|[^"\r\n])+)$"#,
        options: [.caseInsensitive, .anchorsMatchLines]
    )
    private static let unterminatedSingleQuotedKeyValueRegex = try? NSRegularExpression(
        pattern: #"("# + secretAssignmentPrefix + #"\s*)'(?!\[REDACTED(?:_KEY|_HEX)?\]$)((?:\\.|[^'\r\n])+)$"#,
        options: [.caseInsensitive, .anchorsMatchLines]
    )
    private static let keyValueRegex = try? NSRegularExpression(
        pattern: #"("# + secretAssignmentPrefix + #"\s*)(?!["']?\[REDACTED(?:_KEY|_HEX)?\]["']?(?:$|[\s,;&\)\}\]]))(?!""|'')(?!["'](?:$|[\s,;&\)\}\]]))((?:\[REDACTED(?:_KEY|_HEX)?\]|[^\s,;&\)\}\]])+)"#,
        options: .caseInsensitive
    )
    private static let hex64Regex = try? NSRegularExpression(
        pattern: #"(?<![0-9a-fA-F-])[0-9a-fA-F]{64}(?![0-9a-fA-F-])"#,
        options: []
    )
    private static let hex32Regex = try? NSRegularExpression(
        pattern: #"(?<![0-9a-fA-F-])[0-9a-fA-F]{32}(?![0-9a-fA-F-])"#,
        options: []
    )

    public init(maxCount: Int = 600) {
        self.maxCount = max(1, maxCount)
    }

    public func registerSecret(_ secret: String) {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return }
        lock.withLock {
            let exists = sensitiveTokens.contains {
                $0.caseInsensitiveCompare(trimmed) == .orderedSame
            }
            if !exists {
                sensitiveTokens.append(trimmed)
            }
        }
    }

    public func log(_ message: String, category: String = "APP") {
        let redacted = redact(message)
        let entry = Entry(id: UUID(), timestamp: Date(), category: category, message: redacted)
        let (snapshot, callback): ([Entry], (@Sendable ([Entry]) -> Void)?) = lock.withLock {
            entries.append(entry)
            if entries.count > maxCount {
                entries.removeFirst(entries.count - maxCount)
            }
            return (Array(entries.suffix(120)), _onEntriesUpdated)
        }
        callback?(snapshot)
    }

    public func exportText() -> String {
        lock.withLock {
            entries.map { entry in
                "[\(timeFormatter.string(from: entry.timestamp))] [\(entry.category)] \(entry.message)"
            }.joined(separator: "\n")
        }
    }

    public func clear() {
        let callback: (@Sendable ([Entry]) -> Void)? = lock.withLock {
            entries.removeAll()
            return _onEntriesUpdated
        }
        callback?([])
    }

    public func redact(_ text: String) -> String {
        var out = text
        let tokens = lock.withLock {
            sensitiveTokens.sorted { $0.count > $1.count }
        }
        for token in tokens {
            out = out.replacingOccurrences(
                of: token,
                with: "[REDACTED_KEY]",
                options: .caseInsensitive
            )
        }
        if let urlKeyRegex = Self.urlKeyRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = urlKeyRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "$1[REDACTED]"
            )
        }
        if let doubleQuotedRegex = Self.doubleQuotedKeyValueRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = doubleQuotedRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: #"$1"[REDACTED]""#
            )
        }
        if let singleQuotedRegex = Self.singleQuotedKeyValueRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = singleQuotedRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "$1'[REDACTED]'"
            )
        }
        if let unterminatedDoubleRegex = Self.unterminatedDoubleQuotedKeyValueRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = unterminatedDoubleRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: #"$1"[REDACTED]""#
            )
        }
        if let unterminatedSingleRegex = Self.unterminatedSingleQuotedKeyValueRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = unterminatedSingleRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "$1'[REDACTED]'"
            )
        }
        if let keyValueRegex = Self.keyValueRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = keyValueRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "$1[REDACTED]"
            )
        }
        if let bearerRegex = Self.bearerRegex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = bearerRegex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "$1[REDACTED]"
            )
        }
        if let hex64Regex = Self.hex64Regex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = hex64Regex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "[REDACTED_HEX]"
            )
        }
        if let hex32Regex = Self.hex32Regex {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = hex32Regex.stringByReplacingMatches(
                in: out,
                options: [],
                range: range,
                withTemplate: "[REDACTED_HEX]"
            )
        }
        return out
    }
}
