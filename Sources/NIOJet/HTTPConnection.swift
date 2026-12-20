import NIO
import NIOHTTP1


struct HTTPConnection<Globals: HTTPServerGlobals> {

    private let asyncChannel: NIOAsyncChannel<HTTPServerRequestPart, Never>
    private let router: HTTPRouter<Globals>
    private let globals: Globals
    private var channel: Channel { asyncChannel.channel }


    // To be called on the channel's event loop
    init(channel: Channel, router: HTTPRouter<Globals>, globals: Globals) throws {
        try channel.pipeline.syncOperations.configureHTTPServerPipeline(withErrorHandling: false)
        asyncChannel = try NIOAsyncChannel(wrappingChannelSynchronously: channel)
        self.router = router
        self.globals = globals
    }


    func serve() async {
        try? await asyncChannel.executeThenClose { inbound in
            try await handleRequests(inbound)
        }
    }


    // MARK: - private part

    private func handleRequests(_ inbound: NIOAsyncChannelInboundStream<HTTPServerRequestPart>) async throws {
        var requestHead: HTTPRequestHead?
        var requestData: ByteBuffer?
        var requestSize = 0

        do {
            for try await part in inbound {
                switch part {

                    // MARK: HEAD
                    case .head(let head):
                        requestHead = head
                        requestData = nil
                        requestSize = 0


                    // MARK: BODY
                    case .body(var data):
                        // A body over the limit is read to its end and dropped, the answer follows at the end of the request
                        requestSize += data.readableBytes
                        if requestSize > globals.maxHTTPBody {
                            requestData = nil
                        }
                        else if requestData == nil {
                            requestData = data
                        }
                        else {
                            requestData?.writeBuffer(&data)
                        }


                    // MARK: END
                    case .end:
                        guard let requestHead else { return }
                        let response = requestSize > globals.maxHTTPBody ? HTTPResponse(error: .payloadTooLarge()) : await router.route(globals: globals, eventLoop: channel.eventLoop, requestHead: requestHead, requestData: requestData)
                        try await write(response, version: requestHead.version, isKeepAlive: requestHead.isKeepAlive)
                        guard requestHead.isKeepAlive else { return }
                }
            }
        }

        // Comes in its turn, after the requests received before it have been answered
        catch is HTTPParserError {
            try await write(HTTPResponse(error: .badRequest(message: "Malformed HTTP request")), version: .http1_1, isKeepAlive: false)
        }
    }


    private func write(_ response: HTTPResponse, version: HTTPVersion, isKeepAlive: Bool) async throws {
        var encoded = try encode(response, version: version)
        if !isKeepAlive {
            encoded.head.headers.replaceOrAdd(name: "connection", value: "close")
        }
        else if version == .http1_0 {
            encoded.head.headers.replaceOrAdd(name: "connection", value: "keep-alive")
        }

        channel.write(HTTPServerResponsePart.head(encoded.head), promise: nil)
        encoded.body.map {
            channel.write(HTTPServerResponsePart.body(.byteBuffer($0)), promise: nil)
        }
        // Waiting until the socket has taken the response is a must before the connection is closed, or the rest is dropped, and it stops
        // responses piling up behind a client that doesn't read. Skipped otherwise: it costs a thread hop per request
        if isKeepAlive && channel.isWritable {
            channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
        }
        else {
            try await channel.writeAndFlush(HTTPServerResponsePart.end(nil))
        }
    }


    private func encode(_ response: HTTPResponse, version: HTTPVersion) throws -> (head: HTTPResponseHead, body: ByteBuffer?) {
        do {
            return try response.encode(version: version, allocator: channel.allocator)
        }
        catch {
            return try HTTPResponse(error: .internal(message: error.localizedDescription)).encode(version: version, allocator: channel.allocator)
        }
    }
}
