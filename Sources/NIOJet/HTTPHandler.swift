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
    private var requestPath: String = ""
    private var matchGroups: [Substring] = []
    private var responseHTTPVersion: HTTPVersion { requestHead?.version ?? .init(major: 1, minor: 1) }
    private var headersSent: Bool = false
    private var callback: HTTPRouter<Globals>.Callback?
    private var routerError: Error? = nil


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
                requestPath = ""
                headersSent = false
                callback = nil
                matchGroups = []
                routerError = nil

                let contentLength = head.headers["content-length"].first.flatMap(Int.init) ?? 0

                if contentLength > globals.maxHTTPBody {
                    context.close(promise: nil)
                    return
                }

                requestHead = head
                requestData = contentLength > 0 ? context.channel.allocator.buffer(capacity: contentLength) : nil

                do {
                    let path = head.uri.uriPath ?? "/"
                    (callback, matchGroups) = try router.match(method: head.method, path: path)
                    requestPath = path
                }
                catch {
                    routerError = error
                }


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

                let request = HTTPRequest(globals: globals, eventLoop: context.eventLoop, requestHead: requestHead, requestData: requestData, requestPath: requestPath, queryItems: requestHead.uri.uriQueryItems ?? [:], matchGroups: matchGroups)

                // This is where our async world enters the future world (or the other way around?)
                let future = context.eventLoop.makeFutureWithTask { [self] in
                    try await route(request)
                }
                future.whenSuccess { [self] response in
                    emit(response, context: context)
                }
                future.whenFailure { [self] error in
                    let error = error as? ErrorResponse ?? .internal(message: error.localizedDescription)
                    emit(HTTPResponse(error: error), context: context)
                }
                future.whenComplete { _ in
                    if !requestHead.isKeepAlive {
                        context.close(promise: nil)
                    }
                }
        }
    }


    private func route(_ request: HTTPRequest<Globals>) async throws -> HTTPResponse {
        // Either `callback` or `routerError` should be defined at this point
        if let routerError {
            throw routerError
        }
        guard let callback else {
            preconditionFailure()
        }

        switch callback {

            case .get(callback: let callback):
                return HTTPResponse(object: try await callback(request))

            case .jsonBody(type: let type, callback: let callback):
                guard let requestData = request.requestData else {
                    throw ErrorResponse.badRequest(message: "Invalid request body: \(String(describing: type)) expected")
                }

                let object: Decodable
                do {
                    object = try type.jsonDecode(from: requestData)
                }

                // JSON decoding error:
                catch let error as DecodingError {
                    var descr: String
                    switch error {
#if DEBUG
                        case DecodingError.dataCorrupted(let context), DecodingError.keyNotFound(_, let context), DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
                            descr = "\(context.debugDescription) \(context.codingPath.map { $0.stringValue })"
#endif
                        default:
                            descr = error.localizedDescription
                    }
                    throw ErrorResponse.badRequest(message: "JSON error: \(descr)")
                }

                return HTTPResponse(object: try await callback(request, object))
        }
    }


    private func emit(_ response: HTTPResponse, context: ChannelHandlerContext, ignoreExceptions: Bool = false) {
        guard !headersSent else {
            Log.warning("Headers already sent")
            return
        }

        do {
            let buffer = try response.encode(with: context.channel.allocator)

            var head = HTTPResponseHead(version: responseHTTPVersion, status: .init(statusCode: response.status))
            head.headers.replaceOrAdd(name: "content-length", value: String(buffer?.writerIndex ?? 0))
            response.mime.map {
                head.headers.replaceOrAdd(name: "content-type", value: $0)
            }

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


private extension Decodable {

    static func jsonDecode(from: ByteBuffer, dateDecodingStrategy: JSONDecoder.DateDecodingStrategy = .iso8601) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = dateDecodingStrategy
        return try decoder.decode(self, from: from)
    }
}



private extension String {

    var uriPath: String? {
        URLComponents(string: self)?.path
    }

    var uriQueryItems: [String: String]? {
        URLComponents(string: self)?.queryItems?.reduce(into: [String: String]()) {
            $0[$1.name] = $1.value
        }
    }
}
