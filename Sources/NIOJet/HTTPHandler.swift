//
//  HTTPHandler.swift
//  NIOJet
//
//  Created by Hovik Melikyan on 09.03.24.
//

import Foundation
import NIO
import NIOHTTP1


final class HTTPHandler<Globals: HTTPServerGlobals>: ChannelInboundHandler {

    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let router: HTTPRouter<Globals>
    private let globals: Globals
    private var requestHead: HTTPRequestHead?
    private var requestData: ByteBuffer?
    private var responseHTTPVersion: HTTPVersion { requestHead?.version ?? .init(major: 1, minor: 1) }
    private var headersSent: Bool = false


    init(router: HTTPRouter<Globals>, globals: Globals) {
        self.router = router
        self.globals = globals
    }


    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {

            // MARK: HEAD
            case .head(let head):
                requestHead = nil
                requestData = nil
                headersSent = false

                let contentLength = head.headers["content-length"].first.flatMap(Int.init) ?? 0

                if contentLength > globals.maxHTTPBody {
                    context.close(promise: nil)
                    return
                }

                requestHead = head
                requestData = contentLength > 0 ? context.channel.allocator.buffer(capacity: contentLength) : nil


            // MARK: BODY
            case .body(var data):
                // TODO: check for buffer growing too big
                requestData?.writeBuffer(&data)


            // MARK: END
            case .end:
                guard let requestHead else {
                    context.close(promise: nil)
                    return
                }

                // This is where our async world enters the future world (or the other way around?)
                let future = context.eventLoop.makeFutureWithTask { [router, globals, requestData, eventLoop = context.eventLoop] in
                    await router.route(globals: globals, eventLoop: eventLoop, requestHead: requestHead, requestData: requestData)
                }
                future.whenSuccess { [self] response in
                    emit(response, context: context)
                }
                future.whenComplete { _ in
                    if !requestHead.isKeepAlive {
                        context.close(promise: nil)
                    }
                }
        }
    }


    private func emit(_ response: HTTPResponse, context: ChannelHandlerContext, ignoreExceptions: Bool = false) {
        guard !headersSent else {
            Log.warning("Headers already sent")
            return
        }

        do {
            let (head, buffer) = try response.encode(version: responseHTTPVersion, allocator: context.channel.allocator)

            headersSent = true

            context.write(wrapOutboundOut(.head(head)), promise: nil)
            buffer.map {
                context.write(wrapOutboundOut(.body(IOData.byteBuffer($0))), promise: nil)
            }
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
        }
        catch {
            if ignoreExceptions { // repeated error, likely JSON encoding one
                context.close(promise: nil)
            }
            else {
                emit(HTTPResponse(error: .internal(message: error.localizedDescription)), context: context, ignoreExceptions: true)
            }
        }
    }
}
