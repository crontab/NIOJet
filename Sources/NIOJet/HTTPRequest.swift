import NIO
import NIOHTTP1


public final class HTTPRequest<Globals: HTTPServerGlobals>: Sendable {

    public let globals: Globals
    public let eventLoop: EventLoop

    public let requestHead: HTTPRequestHead
    public let requestData: ByteBuffer?
    public let requestPath: String // URI, path only

    // Utilities
    public func queryItem(_ key: String) -> String { queryItems[key] ?? "" }
    public func queryItem(_ key: String, `default`: Int) -> Int { queryItems[key].flatMap { Int($0) } ?? `default` }

    public func match(_ i: Int) -> Substring { matchGroups.indices.contains(i) ? matchGroups[i] : "" } // regex match groups in the URI
    public func matchInt64(_ i: Int) -> Int64 { Int64(match(i)) ?? 0 }

    public func requestHeader(_ name: String) -> String? { requestHead.headers.first(name: name) }

    private let queryItems: [String: String]
    private let matchGroups: [Substring]


    init(globals: Globals, eventLoop: EventLoop, requestHead: HTTPRequestHead, requestData: ByteBuffer?, requestPath: String, queryItems: [String: String], matchGroups: [Substring]) {
        self.globals = globals
        self.eventLoop = eventLoop
        self.requestHead = requestHead
        self.requestData = requestData
        self.requestPath = requestPath
        self.queryItems = queryItems
        self.matchGroups = matchGroups
    }
}
