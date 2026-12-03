import CFNetwork
import Foundation

/// What Gravity Unlocker believes about the *service*, as opposed to the files.
///
/// Only `confirmedAvailable` is positive evidence, and it can only come from a
/// successful, authenticated request made by the client itself. A TCP or TLS
/// connection to a Google host is not evidence of availability and never
/// produces this value.
public enum AvailabilityState: String, Codable, Sendable {
    case unknown
    /// The client logged a completed model response.
    case confirmedAvailable
    /// HTTP 400 `User location is not supported for the API use`, or the
    /// sign-in variant `403 unsupported_location`.
    case regionBlocked
    /// 401 UNAUTHENTICATED / expired session.
    case authorizationRequired
    /// Google asks this account to pass an identity check.
    case verificationRequired
    /// The requested model is not offered to this account.
    case modelUnavailable
    /// 429 RESOURCE_EXHAUSTED.
    case quotaExhausted
    /// 403 without a location reason: this account is restricted.
    case accountRestricted
    /// A workspace or organization policy refused the request.
    case organizationRestricted
    /// No route to the API at all.
    case networkUnreachable

    public var isRegion: Bool { self == .regionBlocked }

    public var level: String {
        switch self {
        case .regionBlocked: "B"
        case .modelUnavailable, .quotaExhausted, .accountRestricted, .organizationRestricted,
             .authorizationRequired, .verificationRequired: "C"
        case .unknown, .confirmedAvailable, .networkUnreachable: "A"
        }
    }
}

/// One observed availability event, with the evidence required by the
/// specification. Deliberately contains no token, no prompt text and no URL with
/// a query string.
public struct AvailabilityEvidence: Codable, Sendable, Identifiable {
    public let observedAt: Date
    public let availability: AvailabilityState
    public let clientVersion: String
    public let clientBuild: String
    public let appType: String
    /// The API host when the log line named one; otherwise nil.
    public let apiHost: String?
    public let httpStatus: Int?
    public let vpnActive: Bool
    public let vpnInterfaces: [String]
    public let activeInterfaces: [String]
    public let networkPathAvailable: Bool
    public let dnsReachable: Bool?
    public let tcpReachable: Bool?
    public let tlsReachable: Bool?
    public let profileState: String
    public let profileID: String?
    public let lastNetworkChange: Date?
    public let source: String
    public var id: String { "\(availability.rawValue)|\(observedAt.timeIntervalSinceReferenceDate)|\(source)" }
}

/// Everything the interface needs to keep local state and service state apart.
public struct RegionalReport: Codable, Sendable {
    public let collectedAt: Date
    public let availability: AvailabilityState
    /// True only when the client itself completed a request successfully.
    public let serviceConfirmed: Bool
    public let latest: AvailabilityEvidence?
    public let recent: [AvailabilityEvidence]
    public let connection: ConnectionSummary
    public let guidance: [String]
    public let notes: [String]
}

public struct ConnectionSummary: Codable, Sendable {
    public let internetPath: Bool
    public let activeInterfaces: [String]
    public let vpnInterfaces: [String]
    public let systemProxyConfigured: Bool
    public let systemProxyHost: String?
    public let ipv4Reachable: Bool?
    public let ipv6Reachable: Bool?
    public let changedSinceLastCheck: Bool
    public let lastChange: Date?
    public let fingerprint: String
}

/// Level A: the client's own local state. Level B: a server refusal. Level C:
/// account, quota and organization limits. The three are never merged into a
/// single "works" flag.
public enum RegionalDiagnostics {
    // MARK: Level A — classification of client log lines

    /// Markers that describe the *service*, taken from the client's own logs.
    /// Order matters: the specific region refusal is checked before generic 4xx.
    public static func classify(_ line: String) -> AvailabilityState? {
        let text = line.lowercased()

        // A completed model answer. Both markers must be present in one line,
        // exactly as the client writes them, so an unrelated "200" cannot match.
        if text.contains("streamgeneratecontent") && text.contains("responseid:") {
            return .confirmedAvailable
        }
        if text.contains("user location is not supported") { return .regionBlocked }
        if text.contains("unsupported_location") { return .regionBlocked }
        if text.contains("validation_required") || text.contains("validation_url") { return .verificationRequired }
        if text.contains("failed_precondition") { return .regionBlocked }
        if text.contains("unauthenticated") || (text.contains("401") && text.contains("unauthorized")) {
            return .authorizationRequired
        }
        if text.contains("resource_exhausted") || (text.contains("429") && text.contains("quota")) {
            return .quotaExhausted
        }
        if text.contains("model") && (text.contains("not available") || text.contains("not found") || text.contains("unsupported")) {
            return .modelUnavailable
        }
        if text.contains("permission_denied") || text.contains("permission denied") {
            return text.contains("organization") || text.contains("workspace") || text.contains("admin")
                ? .organizationRestricted : .accountRestricted
        }
        if text.contains("no route to host") || text.contains("network is unreachable") ||
            (text.contains("dns") && text.contains("fail")) {
            return .networkUnreachable
        }
        return nil
    }

    /// Distinguishes the regional HTTP 400 from every other 400.
    public static func classifyHTTP(status: Int, body: String) -> AvailabilityState? {
        let text = body.lowercased()
        if status == 400 {
            if text.contains("user location is not supported") { return .regionBlocked }
            if text.contains("unsupported_location") { return .regionBlocked }
            return nil
        }
        switch status {
        case 401: return .authorizationRequired
        case 403:
            if text.contains("unsupported_location") || text.contains("user location") { return .regionBlocked }
            return text.contains("organization") || text.contains("workspace") ? .organizationRestricted : .accountRestricted
        case 429: return .quotaExhausted
        default: return nil
        }
    }

    // MARK: Evidence collection

    public struct AvailabilityEvent: Codable, Sendable, Identifiable {
        public let date: Date
        public let availability: AvailabilityState
        public let apiHost: String?
        public let httpStatus: Int?
        public let source: String
        public let clientVersion: String?
        public var id: String { "\(availability.rawValue)|\(date.timeIntervalSinceReferenceDate)|\(source)" }
    }

    public static func evidence(_ event: AvailabilityEvent, app: Installation?, assessment: ProfileAssessment,
                                network: NetworkReport?, lastChange: Date?) -> AvailabilityEvidence {
        let endpoint = network?.endpoints.first { $0.host == event.apiHost }
        return AvailabilityEvidence(observedAt: event.date, availability: event.availability,
                                    clientVersion: app?.version ?? event.clientVersion ?? "unknown",
                                    clientBuild: app?.build ?? "unknown",
                                    appType: app.map { $0.identifier == "com.google.antigravity-ide" ? "ide" : "desktop" } ?? "unknown",
                                    apiHost: event.apiHost, httpStatus: event.httpStatus,
                                    vpnActive: !(network?.vpnInterfaces.isEmpty ?? true),
                                    vpnInterfaces: network?.vpnInterfaces ?? [],
                                    activeInterfaces: network?.activeInterfaces ?? [],
                                    networkPathAvailable: network?.internetPath ?? false,
                                    dnsReachable: endpoint?.dns.success,
                                    tcpReachable: endpoint?.tcp.success,
                                    tlsReachable: endpoint?.tls.success,
                                    profileState: assessment.state.rawValue,
                                    profileID: assessment.profile?.id,
                                    lastNetworkChange: lastChange,
                                    source: event.source)
    }

    /// Scans the client's recent log window for availability markers.
    public static func events(in errors: [ClientError]) -> [AvailabilityEvent] {
        errors.compactMap { error in
            guard let state = map(error.category) else { return nil }
            return AvailabilityEvent(date: error.date, availability: state, apiHost: nil,
                                     httpStatus: nil, source: error.source, clientVersion: nil)
        }
    }

    private static func map(_ category: ErrorCategory) -> AvailabilityState? {
        switch category {
        case .region: .regionBlocked
        case .authorization: .authorizationRequired
        case .permission: .accountRestricted
        case .quota: .quotaExhausted
        case .unavailable, .server, .timeout, .refused, .tls: .networkUnreachable
        case .precondition, .crash: nil
        }
    }

    // MARK: Connection summary

    public static func connection(from network: NetworkReport?, previousFingerprint: String?,
                                  previousChange: Date?) -> ConnectionSummary {
        let fingerprint = fingerprint(of: network)
        let changed = previousFingerprint != nil && previousFingerprint != fingerprint
        let proxy = systemProxy()
        let v4 = network?.endpoints.contains { $0.dns.success && $0.tcp.success } ?? false
        return ConnectionSummary(internetPath: network?.internetPath ?? false,
                                 activeInterfaces: network?.activeInterfaces ?? [],
                                 vpnInterfaces: network?.vpnInterfaces ?? [],
                                 systemProxyConfigured: proxy.configured,
                                 systemProxyHost: proxy.host,
                                 ipv4Reachable: v4 ? true : nil,
                                 ipv6Reachable: nil,
                                 changedSinceLastCheck: changed,
                                 lastChange: changed ? .now : previousChange,
                                 fingerprint: fingerprint)
    }

    public static func fingerprint(of network: NetworkReport?) -> String {
        guard let network else { return "none" }
        let hosts = network.endpoints.map { "\($0.host):\($0.dns.success)\($0.tcp.success)\($0.tls.success)" }
        return ([network.internetPath ? "up" : "down"] + network.activeInterfaces + hosts).joined(separator: "|")
    }

    public static func systemProxy() -> (configured: Bool, host: String?) {
        // CFNetwork reports the user's own proxy settings. Gravity Unlocker never
        // installs, changes or bypasses them.
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
            return (false, nil)
        }
        let enabled = (settings[kCFNetworkProxiesHTTPEnable as String] as? Bool ?? false) ||
            (settings[kCFNetworkProxiesHTTPSEnable as String] as? Bool ?? false) ||
            (settings[kCFNetworkProxiesSOCKSEnable as String] as? Bool ?? false)
        let host = (settings[kCFNetworkProxiesHTTPProxy as String] as? String) ??
            (settings[kCFNetworkProxiesHTTPSProxy as String] as? String) ??
            (settings[kCFNetworkProxiesSOCKSProxy as String] as? String)
        return (enabled, enabled ? host : nil)
    }

    // MARK: Report

    public static func report(app: Installation?, assessment: ProfileAssessment, errors: [ClientError],
                              network: NetworkReport?, previousFingerprint: String? = nil,
                              previousChange: Date? = nil,
                              logEvents: [AvailabilityEvent] = []) -> RegionalReport {
        let derived = events(in: errors)
        let all = (logEvents + derived).sorted { $0.date > $1.date }
        let latest = all.first
        let connection = connection(from: network, previousFingerprint: previousFingerprint,
                                    previousChange: previousChange)
        let availability = latest?.availability ?? .unknown
        let confirmed = all.contains { $0.availability == .confirmedAvailable }
        let observed = latest.map {
            evidence($0, app: app, assessment: assessment, network: network, lastChange: connection.lastChange)
        }
        var guidance: [String] = []
        switch availability {
        case .regionBlocked:
            guidance = [
                "The refusal came from Google's servers, not from the local files.",
                "Check that the account's country is one where Antigravity is offered.",
                "If a VPN is in use, confirm the exit is in a supported country and that Antigravity itself uses that route.",
                "A reachable TCP or TLS connection does not mean the API accepted the request."
            ]
        case .authorizationRequired:
            guidance = ["Sign in again in the official client.", "This is not a regional restriction."]
        case .quotaExhausted:
            guidance = ["A quota or rate limit was reached.", "This is not a regional restriction."]
        case .accountRestricted, .organizationRestricted:
            guidance = ["The account or its organization refused the request.",
                        "This is not a regional restriction; check the plan and workspace policy."]
        case .modelUnavailable:
            guidance = ["The requested model is not offered to this account.", "Check the model picker and the plan."]
        case .verificationRequired:
            guidance = ["Google asks this account to complete an identity check.", "Open the link shown by the official client."]
        case .networkUnreachable:
            guidance = ["No route to the API was available.", "Check DNS, the current network and the VPN route."]
        case .confirmedAvailable:
            guidance = ["The client itself completed a request; the service is reachable right now."]
        case .unknown:
            guidance = ["No availability evidence in the recent log window.",
                        "Silence is not proof of access: run a request in Antigravity to confirm."]
        }
        let notes = [
            "Local component state: \(assessment.state.rawValue).",
            "Service state is derived only from the client's own requests."
        ]
        let recentEvidence = all.prefix(20).map {
            evidence($0, app: app, assessment: assessment, network: network, lastChange: connection.lastChange)
        }
        return RegionalReport(collectedAt: .now, availability: availability, serviceConfirmed: confirmed,
                              latest: observed, recent: recentEvidence, connection: connection,
                              guidance: guidance, notes: notes)
    }
}
