import NIO
import NIOHTTP1


struct HTTPConnection<Globals: HTTPServerGlobals>: Sendable {

    private let asyncChannel: NIOAsyncChannel<HTTPServerRequestPart, Never>
    private let router: HTTPRouter<Globals>
    private let globals: Globals
    private let connections: HTTPConnections
    private var channel: Channel { asyncChannel.channel }


    // To be called on the channel's event loop
    init(channel: Channel, router: HTTPRouter<Globals>, globals: Globals, connections: HTTPConnections) throws {
        // Without NIO's pipelining handler: it stops reads while a response is pending, and macOS reports a client that left only on a read
        try channel.pipeline.syncOperations.configureHTTPServerPipeline(withPipeliningAssistance: false, withErrorHandling: false)
        try channel.pipeline.syncOperations.addHandler(HTTPConnectionShutdownHandler())
        asyncChannel = try NIOAsyncChannel(wrappingChannelSynchronously: channel)
        self.router = router
        self.globals = globals
        self.connections = connections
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
                        let response = requestSize > globals.maxHTTPBody ? HTTPResponse(error: .payloadTooLarge()) : try await router.route(globals: globals, requestHead: requestHead, requestData: requestData)
                        if let body = response.body {
                            return await writeStream(response, body: body, version: requestHead.version)
                        }
                        let isKeepAlive = requestHead.isKeepAlive && !connections.isShuttingDown
                        try await write(response, version: requestHead.version, isKeepAlive: isKeepAlive)
                        guard isKeepAlive else { return }
                }
            }

            // Nothing more to read, but what was written without waiting may still be on its way; returns once the socket has taken it
            if channel.isActive {
                try await channel.close(mode: .output)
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


    // The connection closes after every stream. If that happens before the last chunk, the client knows that the stream was cut short
    private func writeStream(_ response: HTTPResponse, body: HTTPResponse.Body, version: HTTPVersion) async {
        var head = HTTPResponseHead(version: version, status: .init(statusCode: response.status), headers: response.headers)
        head.headers.replaceOrAdd(name: "connection", value: "close")
        do {
            try await channel.writeAndFlush(HTTPServerResponsePart.head(head))
            try await body {
                try await channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer($0)))
            }
            try await channel.writeAndFlush(HTTPServerResponsePart.end(nil))
        }
        catch {
            if channel.isActive {
                Log.error("Response cut short: \(error)")
            }
        }
    }


    private func encode(_ response: HTTPResponse, version: HTTPVersion) throws -> (head: HTTPResponseHead, body: ByteBuffer?) {
        do {
            return try response.encode(version: version, allocator: channel.allocator)
        }
        catch {
            return try HTTPResponse(error: .internal(error)).encode(version: version, allocator: channel.allocator)
        }
    }
}


// When the server shuts down, ends the input of a connection that has no request under way, which ends its loop; a request that is
// being received stays, its response is the last one
private final class HTTPConnectionShutdownHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart

    private var isReceivingRequest = false


    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
            case .head:
                isReceivingRequest = true
            case .body:
                break
            case .end:
                isReceivingRequest = false
        }
        context.fireChannelRead(data)
    }


    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is HTTPConnections.ShutdownEvent && !isReceivingRequest {
            context.fireUserInboundEventTriggered(ChannelEvent.inputClosed)
        }
        else {
            context.fireUserInboundEventTriggered(event)
        }
    }
}
