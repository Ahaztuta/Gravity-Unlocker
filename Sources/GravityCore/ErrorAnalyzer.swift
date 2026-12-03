import Foundation

public enum ErrorCategory: String, Codable, Sendable {
    case region, precondition, authorization, permission, quota, server, unavailable, timeout, refused, tls, crash

    public var advice: (cause: String, action: String) {
        switch self {
        case .region: ("The service rejected the location.", "Check the account country and Google's supported territories.")
        case .precondition: ("An API prerequisite failed.", "Check account and organization requirements.")
        case .authorization: ("The session is missing or expired.", "Sign in again in the official client.")
        case .permission: ("The account lacks permission.", "Check organization policy and account permissions.")
        case .quota: ("The service reported a quota or rate limit.", "Check quota and retry after the limit resets.")
        case .server: ("The server reported an internal error.", "Retry later.")
        case .unavailable: ("The service reported temporary unavailability.", "Retry later and run network diagnostics.")
        case .timeout: ("The operation exceeded its time limit.", "Check DNS, connection latency and current VPN routing.")
        case .refused: ("The remote or local listener refused access.", "Check TCP reachability and local firewall settings.")
        case .tls: ("The secure connection failed.", "Check system time and run the TLS probe.")
        case .crash: ("The language server process exited unexpectedly.", "Save your work, restart the client and check its signature.")
        }
    }
}

public struct ClientError: Codable, Hashable, Identifiable, Sendable {
    public let category: ErrorCategory
    public let date: Date
    public let estimatedTime: Bool
    public let source: String
    public var id: String { "\(category.rawValue)|\(date.timeIntervalSinceReferenceDate)|\(source)" }

    public init(category: ErrorCategory, date: Date, estimatedTime: Bool, source: String) {
        self.category = category
        self.date = date
        self.estimatedTime = estimatedTime
        self.source = source
    }

}

public enum ErrorAnalyzer {
    public static func classify(_ text: String) -> ErrorCategory? {
        let line = text.lowercased()
        if line.contains("user location is not supported") { return .region }
        let markers: [(String, ErrorCategory)] = [
            ("failed_precondition", .precondition), ("unauthenticated", .authorization),
            ("permission_denied", .permission), ("resource_exhausted", .quota),
            ("500\\b.{0,32}\\binternal|\\binternal\\b.{0,32}\\b500", .server),
            ("503\\b.{0,32}\\bunavailable|\\bunavailable\\b.{0,32}\\b503", .unavailable),
            (#"language server.{0,50}(crash|exited unexpectedly)"#, .crash),
            (#"tls error|tls handshake failed|certificate verify failed|ssl error"#, .tls),
            (#"connection refused|econnrefused"#, .refused),
            (#"\btimeout\b|timed out|deadline_exceeded"#, .timeout)
        ]
        return markers.first { line.range(of: $0.0, options: .regularExpression) != nil }?.1
    }
}
