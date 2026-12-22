//
//  MySQLConnectionPool.swift
//  MySQLNIOEx
//
//  Created by Hovik Melikyan on 09.03.24.
//

import Synchronization
import MySQLNIO


public struct MySQLConfiguration: Sendable {
    public let address: @Sendable () throws -> SocketAddress
    public let username: String
    public let password: String
    public let database: String?
    public let tlsConfiguration: TLSConfiguration?

    public init(hostname: String, port: Int = 3306, username: String, password: String, database: String? = nil, tlsConfiguration: TLSConfiguration? = .makeClientConfiguration()) {
        self.address = {
            try SocketAddress.makeAddressResolvingHost(hostname, port: port)
        }
        self.username = username
        self.database = database
        self.password = password
        self.tlsConfiguration = tlsConfiguration
    }

    public init(unixDomainSocketPath: String, username: String, password: String, database: String? = nil) {
        self.address = {
            try SocketAddress.init(unixDomainSocketPath: unixDomainSocketPath)
        }
        self.username = username
        self.password = password
        self.database = database
        self.tlsConfiguration = nil
    }
}


public final class MySQLConnectionPool: Sendable {

    public init(configuration: MySQLConfiguration, maxConnections: Int, logger: Logger) {
        precondition(maxConnections > 0, "maxConnections must be positive")
        self.configuration = configuration
        self.maxConnections = maxConnections
        self.logger = logger
    }


    public func withConnection<Result>(_ closure: (MySQLConnection) async throws -> Result) async throws -> Result {
        let connection = try await lease()
        defer {
            release(connection)
        }
        return try await closure(connection)
    }


    // Connections in use are closed when they come back
    public func shutdown() async {
        let (idle, waiters) = state.withLock { state in
            state.isShutdown = true
            defer {
                state.idle = []
                state.waiters = []
            }
            return (state.idle, state.waiters)
        }
        for waiter in waiters {
            waiter.continuation.resume(throwing: MySQLError.closed)
        }
        for connection in idle {
            try? await connection.close().get()
        }
    }


    // MARK: - private part

    private func lease() async throws -> MySQLConnection {
        let id = lastWaiterID.add(1, ordering: .relaxed).newValue
        let idle: MySQLConnection? = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { state in
                    if state.isShutdown {
                        continuation.resume(throwing: MySQLError.closed)
                    }
                    else if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    }
                    else if let connection = state.idle.popLast() {
                        continuation.resume(returning: connection)
                    }
                    else if state.connectionCount < maxConnections {
                        state.connectionCount += 1
                        continuation.resume(returning: nil)
                    }
                    else {
                        state.waiters.append((id, continuation))
                    }
                }
            }
        } onCancel: {
            let waiter = state.withLock { state in
                state.waiters
                    .firstIndex { $0.id == id }
                    .map { state.waiters.remove(at: $0) }
            }
            waiter?.continuation.resume(throwing: CancellationError())
        }
        if let idle {
            if !idle.isClosed {
                return idle
            }
            logger.warning("MySQL connection closed while idle, opening a new one")
        }
        do {
            return try await connect()
        }
        catch {
            logger.error("MySQL connect failed: \(error)")
            release(nil)
            throw error
        }
    }


    private func release(_ connection: MySQLConnection?) {
        let open = connection.flatMap { $0.isClosed ? nil : $0 }
        if connection != nil, open == nil {
            logger.warning("MySQL connection closed while in use")
        }
        let (waiter, isShutdown): (Waiter?, Bool) = state.withLock { state in
            if state.isShutdown {
                return (nil, true)
            }
            if !state.waiters.isEmpty {
                return (state.waiters.removeFirst(), false)
            }
            if let open {
                state.idle.append(open)
            }
            else {
                state.connectionCount -= 1
            }
            return (nil, false)
        }
        waiter?.continuation.resume(returning: open)
        if isShutdown, let open {
            // Held until closed: the driver asserts that in its deinit
            open.close().whenComplete { _ in _ = open }
        }
    }


    private func connect() async throws -> MySQLConnection {
        let address = try configuration.address()
        let eventLoop = MultiThreadedEventLoopGroup.singleton.any()
        // On the event loop, or the server's greeting can arrive before the driver's handlers are in place
        return try await eventLoop
            .flatSubmit { [configuration, logger] in
                MySQLConnection.connect(to: address, username: configuration.username, database: configuration.database ?? configuration.username, password: configuration.password, tlsConfiguration: configuration.tlsConfiguration, enforceTLS: true, logger: logger, on: eventLoop)
            }
            .get()
    }


    // A waiter resumed with nil opens a connection of its own: `connectionCount` already includes it
    private typealias Waiter = (id: Int, continuation: CheckedContinuation<MySQLConnection?, any Error>)

    private struct State {
        var idle: [MySQLConnection] = []
        var waiters: [Waiter] = []
        var connectionCount = 0
        var isShutdown = false
    }

    private let configuration: MySQLConfiguration
    private let maxConnections: Int
    private let logger: Logger
    private let state = Mutex(State())
    private let lastWaiterID = Atomic(0)
}
