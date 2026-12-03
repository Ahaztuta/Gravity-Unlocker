import Darwin
import Foundation
import Network

public struct ProbeResult: Codable, Sendable {
    public let success: Bool
    public let milliseconds: Int
    public let detail: String
    public let interfaces: [String]

    public init(success: Bool, milliseconds: Int, detail: String, interfaces: [String]) {
        self.success = success
        self.milliseconds = milliseconds
        self.detail = detail
        self.interfaces = interfaces
    }

}

public struct EndpointResult: Codable, Identifiable, Sendable {
    public let host: String
    public let dns: ProbeResult
    public let tcp: ProbeResult
    public let tls: ProbeResult
    public var id: String { host }

    public init(host: String, dns: ProbeResult, tcp: ProbeResult, tls: ProbeResult) {
        self.host = host
        self.dns = dns
        self.tcp = tcp
        self.tls = tls
    }
}

public struct NetworkReport: Codable, Sendable {
    public let observedAt: Date
    public let internetPath: Bool
    public let activeInterfaces: [String]
    public let vpnInterfaces: [String]
    public let endpoints: [EndpointResult]

    public init(observedAt: Date, internetPath: Bool, activeInterfaces: [String],
                vpnInterfaces: [String], endpoints: [EndpointResult]) {
        self.observedAt = observedAt
        self.internetPath = internetPath
        self.activeInterfaces = activeInterfaces
        self.vpnInterfaces = vpnInterfaces
        self.endpoints = endpoints
    }

}

public struct IPInformation: Codable, Sendable {
    public let ip: String
    public let country: String

    enum CodingKeys: String, CodingKey {
        case ip
        case country = "country_code"
    }
}

public enum VPNDetector {
    public static func isTunnel(_ name: String) -> Bool {
        ["utun", "tun", "tap", "ppp", "ipsec", "wg"].contains { prefix in
            name.hasPrefix(prefix) && name.dropFirst(prefix.count).first?.isNumber == true
        }
    }

    public static func activeInterfaces() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return [] }
        defer { freeifaddrs(list) }
        var names: Set<String> = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = list
        while let current = cursor {
            let item = current.pointee
            cursor = item.ifa_next
            guard item.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  item.ifa_flags & UInt32(IFF_LOOPBACK) == 0, let address = item.ifa_addr,
                  address.pointee.sa_family == AF_INET || address.pointee.sa_family == AF_INET6 else { continue }
            names.insert(String(cString: item.ifa_name))
        }
        return names.sorted()
    }
}

public enum EndpointChecker {
    public static func check(_ host: String) async -> EndpointResult {
        async let dns = resolve(host)
        async let tcp = connect(host, tls: false)
        async let tls = connect(host, tls: true)
        return await EndpointResult(host: host, dns: dns, tcp: tcp, tls: tls)
    }

    private static func resolve(_ host: String) async -> ProbeResult {
        let start = DispatchTime.now()
        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "gravity.dns")
            let probe = ProbeCompletion(start: start, continuation: continuation)
            queue.asyncAfter(deadline: .now() + .seconds(5)) {
                probe.finish(false, "DNS timed out")
            }
            DispatchQueue.global(qos: .utility).async {
                var info: UnsafeMutablePointer<addrinfo>?
                var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                                     ai_protocol: IPPROTO_TCP, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
                let result = getaddrinfo(host, "443", &hints, &info)
                if let info { freeaddrinfo(info) }
                queue.async {
                    probe.finish(result == 0, result == 0 ? "Resolved" : String(cString: gai_strerror(result)))
                }
            }
        }
    }

    private static func connect(_ host: String, tls: Bool) async -> ProbeResult {
        let start = DispatchTime.now()
        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "gravity.endpoint")
            let connection = NWConnection(host: NWEndpoint.Host(host), port: .https, using: tls ? .tls : .tcp)
            let probe = ProbeCompletion(start: start, continuation: continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let interfaces = connection.currentPath.map { path in
                        path.availableInterfaces.filter { interface in
                            path.usesInterfaceType(interface.type)
                        }.map(\.name).sorted()
                    } ?? []
                    probe.finish(true, tls ? "TLS handshake completed" : "TCP connected", interfaces)
                case .failed(let error): probe.finish(false, String(describing: error))
                case .cancelled: probe.finish(false, "Connection cancelled")
                default: return
                }
                connection.stateUpdateHandler = nil
                connection.cancel()
            }
            queue.asyncAfter(deadline: .now() + .seconds(6)) {
                probe.finish(false, "Connection timed out")
                connection.stateUpdateHandler = nil
                connection.cancel()
            }
            connection.start(queue: queue)
        }
    }
}

// Each probe confines completion to one serial queue.
private final class ProbeCompletion: @unchecked Sendable {
    private let start: DispatchTime
    private var continuation: CheckedContinuation<ProbeResult, Never>?

    init(start: DispatchTime, continuation: CheckedContinuation<ProbeResult, Never>) {
        self.start = start
        self.continuation = continuation
    }

    func finish(_ success: Bool, _ detail: String, _ interfaces: [String] = []) {
        guard let continuation else { return }
        self.continuation = nil
        let elapsed = (DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
        continuation.resume(returning: ProbeResult(success: success, milliseconds: Int(elapsed),
                                                  detail: detail, interfaces: interfaces))
    }
}

public enum NetworkDiagnostics {
    public static let hosts = ["cloudcode-pa.googleapis.com", "daily-cloudcode-pa.googleapis.com", "aicode.googleapis.com"]

    public static func run() async -> NetworkReport {
        async let internet = pathAvailable()
        let endpoints = await withTaskGroup(of: EndpointResult.self) { group in
            for host in hosts { group.addTask { await EndpointChecker.check(host) } }
            var results: [EndpointResult] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.host < $1.host }
        }
        let interfaces = VPNDetector.activeInterfaces()
        return await NetworkReport(observedAt: .now, internetPath: internet, activeInterfaces: interfaces,
                                   vpnInterfaces: interfaces.filter(VPNDetector.isTunnel), endpoints: endpoints)
    }

    private static func pathAvailable() async -> Bool {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                monitor.pathUpdateHandler = nil
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied)
            }
            monitor.start(queue: DispatchQueue(label: "gravity.path"))
        }
    }

    public static func externalIP() async throws -> IPInformation {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let endpoint = URL(string: "https://ipapi.co/json/")!
        let (data, response) = try await session.data(from: endpoint)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.url?.scheme == "https", response.url?.host == endpoint.host else {
            throw GravityError.message("The public IP service did not return a valid response.")
        }
        return try JSONDecoder().decode(IPInformation.self, from: data)
    }
}
