//
//  HTTPServer.swift
//  NIOJet
//
//  Created by Hovik Melikyan on 08.03.24.
//

import Foundation
import NIO


public protocol HTTPServerGlobals: Sendable {
    var bindAddress: SocketAddress { get }
    var maxHTTPBody: Int { get }
    var shutdownTimeout: Duration { get }

    func shutdown() async
}


public extension HTTPServerGlobals {
    var shutdownTimeout: Duration { .seconds(30) }
}


public final class HTTPServer<Globals: HTTPServerGlobals> {

    /// Creates a server object and stores a config object that will be subsequently passed to each newly created HTTPHandler. The config object is opaque to the server and can be anything.
    public init(globals: Globals) {
        self.globals = globals
    }


    /// Adds a GET route
    @discardableResult
    public func get(path: String, handler: @escaping @Sendable (_ request: HTTPRequest<Globals>) async throws -> Encodable) -> Self {
        router.add(method: .GET, path: path, callback: handler)
        return self
    }


    /// Adds a POST route that assumes the request body should contain a JSON object of type `type`
    @discardableResult
    public func post<T: Decodable & Sendable>(path: String, type: T.Type, callback: @escaping @Sendable (_ request: HTTPRequest<Globals>, _ object: T) async throws -> Encodable) -> Self {
        router.add(method: .POST, path: path) { try await callback($0, $0.jsonBody(type)) }
        return self
    }


    /// Adds a PUT route that assumes the request body should contain a JSON object of type `type`
    @discardableResult
    public func put<T: Decodable & Sendable>(path: String, type: T.Type, callback: @escaping @Sendable (_ request: HTTPRequest<Globals>, _ object: T) async throws -> Encodable) -> Self {
        router.add(method: .PUT, path: path) { try await callback($0, $0.jsonBody(type)) }
        return self
    }


    /// Adds a PATCH route that assumes the request body should contain a JSON object of type `type`
    @discardableResult
    public func patch<T: Decodable & Sendable>(path: String, type: T.Type, callback: @escaping @Sendable (_ request: HTTPRequest<Globals>, _ object: T) async throws -> Encodable) -> Self {
        router.add(method: .PATCH, path: path) { try await callback($0, $0.jsonBody(type)) }
        return self
    }


    /// Adds a DELETE route
    @discardableResult
    public func delete(path: String, handler: @escaping @Sendable (_ request: HTTPRequest<Globals>) async throws -> Encodable) -> Self {
        router.add(method: .DELETE, path: path, callback: handler)
        return self
    }


    /// Runs the service; should be called after routes are addded. Returns only after a graceful shutdown, i.e. when SIGINT or SIGTERM is received.
    public func run() async throws {
        let group = MultiThreadedEventLoopGroup.singleton
        let connections = HTTPConnections()
        let signalQueue = DispatchQueue(label: "io.NIOJet.signalHandlingQueue")
        let signalSources = [SIGINT, SIGTERM].map { signalNumber in
            signal(signalNumber, SIG_IGN)
            return DispatchSource.makeSignalSource(signal: signalNumber, queue: signalQueue)
        }
        let fullyShutdownPromise: EventLoopPromise<Void> = group.next().makePromise()
        for signalSource in signalSources {
            signalSource.setEventHandler {
                signalSources.forEach { $0.cancel() }
                Log.info("Received signal, initiating shutdown.")
                connections.shutdown(promise: fullyShutdownPromise)
            }
            signalSource.resume()
        }

        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 256)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .serverChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(AcceptErrorHandler())
                    connections.listen(channel)
                }
            }
            .childChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(ChannelOptions.maxMessagesPerRead, value: 1)
            .childChannelInitializer { [router, globals] channel in
                channel.eventLoop.makeCompletedFuture {
                    let connection = try HTTPConnection(channel: channel, router: router, globals: globals, connections: connections)
                    connections.insert(channel)
                    let task = Task {
                        await connection.serve()
                        connections.remove(channel)
                    }
                    // A handler still running when its connection closes is cancelled: nobody is left to answer
                    channel.closeFuture.whenComplete { _ in
                        task.cancel()
                    }
                }
            }

        do {
            if let path = globals.bindAddress.pathname {
                // A socket file that refuses connections was left by a killed instance; anything else at the path stays, and the bind fails
                let isRefused = try await ClientBootstrap(group: group)
                    .connect(unixDomainSocketPath: path)
                    .flatMap { $0.close() }
                    .map { false }
                    .flatMapErrorThrowing { ($0 as? IOError)?.errnoCode == ECONNREFUSED }
                    .get()
                if isRefused, (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeSocket {
                    try FileManager.default.removeItem(atPath: path)
                }
            }

            // Bind the socket
            let server = try await bootstrap.bind(to: globals.bindAddress).get()

            if let path = globals.bindAddress.pathname {
                // Set the socket file permissions to 777, otherwise Nginx can't open it even if run as root
                try FileManager.default.setAttributes([.posixPermissions: NSNumber(0o777)], ofItemAtPath: path)
            }

            // Wait forever, or until SIGINT (Ctrl-C) or SIGTERM
            Log.info("Server is running on \(globals.bindAddress.description), pid=\(getpid())")
            try await server.closeFuture.get()

            // NIO closes the listener itself on an accept error it has no recovery for; without a shutdown the process would stay, refusing every connection
            if !connections.isShuttingDown {
                Log.error("Listener closed, shutting down the server")
                connections.shutdown(promise: fullyShutdownPromise)
            }
        }

        catch {
            await globals.shutdown()
            throw ServerError.bindFailed(message: "Bind failed, shutting down the server - \(error)")
        }

        let shutdownTimeoutTask = Task { [globals] in
            try await Task.sleep(for: globals.shutdownTimeout)
            connections.close()
        }
        try await fullyShutdownPromise.futureResult.get()
        shutdownTimeoutTask.cancel()
        await globals.shutdown()
    }


    // MARK: - internal & private

    private var router = HTTPRouter<Globals>()
    private let globals: Globals
}


// Pauses the listener after an accept error that would repeat, e.g. out of file descriptors: NIO retries at once, and where the connection stays queued (Linux) that is a busy loop
private final class AcceptErrorHandler: ChannelInboundHandler {
    typealias InboundIn = Channel

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if let ioError = error as? IOError, [EMFILE, ENFILE, ENOBUFS, ENOMEM].contains(ioError.errnoCode) {
            Log.error("Accept failed, retrying in a second: \(ioError)")
            let channel = context.channel
            _ = channel.setOption(.autoRead, value: false)
            channel.eventLoop.scheduleTask(in: .seconds(1)) {
                _ = channel.setOption(.autoRead, value: true)
            }
        }
        context.fireErrorCaught(error)
    }
}


public enum ServerError: LocalizedError {
    case bindFailed(message: String)
    case config(message: String)

    public var errorDescription: String? {
        switch self {
            case .bindFailed(let message), .config(let message):
                message
        }
    }
}


private extension HTTPRequest {

    func jsonBody<T: Decodable>(_ type: T.Type) throws -> T {
        guard let requestData else {
            throw ErrorResponse.badRequest(message: "Invalid request body: \(type) expected")
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(type, from: requestData)
        }
        catch let error as DecodingError {
            var descr: String
            switch error {
#if DEBUG
                case .dataCorrupted(let context), .keyNotFound(_, let context), .typeMismatch(_, let context), .valueNotFound(_, let context):
                    descr = "\(context.debugDescription) \(context.codingPath.map { $0.stringValue })"
#endif
                default:
                    descr = error.localizedDescription
            }
            throw ErrorResponse.badRequest(message: "JSON error: \(descr)")
        }
    }
}
