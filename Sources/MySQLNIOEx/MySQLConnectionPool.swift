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

    // TCP only: over a Unix socket mysql-nio 1.10.0 crashes the process when mysqld shuts down with a statement in flight, and cannot log in a caching_sha2_password account after a mysqld restart
    public init(hostname: String, port: Int = 3306, username: String, password: String, database: String? = nil, tlsConfiguration: TLSConfiguration? = .makeClientConfiguration()) {
        self.address = {
            try SocketAddress.makeAddressResolvingHost(hostname, port: port)
        }
        self.username = username
        self.database = database
        self.password = password
        self.tlsConfiguration = tlsConfiguration
    }
}


public enum MySQLConnectionPoolError: Error {
    case waitTimeout
    case connectFailed(any Error)
}


public final class MySQLConnectionPool: Sendable {

    public init(configuration: MySQLConfiguration, maxConnections: Int, waitTimeout: Duration = .seconds(3), connectTimeout: Duration = .seconds(3), logger: Logger) {
        precondition(maxConnections > 0, "maxConnections must be positive")
        self.configuration = configuration
        self.maxConnections = maxConnections
        self.waitTimeout = waitTimeout
        self.connectTimeout = connectTimeout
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
        var waitTimeoutTask: Task<Void, any Error>?
        defer {
            waitTimeoutTask?.cancel()
        }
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
                        waitTimeoutTask = Task {
                            try await Task.sleep(for: waitTimeout)
                            guard let waiter = removeWaiter(id) else { return }
                            logger.error("No free MySQL connection after \(waitTimeout)")
                            waiter.continuation.resume(throwing: MySQLConnectionPoolError.waitTimeout)
                        }
                    }
                }
            }
        } onCancel: {
            removeWaiter(id)?.continuation.resume(throwing: CancellationError())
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
            // A MySQLError is MySQL's own refusal (wrong password, unknown database), not an outage: a retry would not help
            throw error is MySQLError ? error : MySQLConnectionPoolError.connectFailed(error)
        }
    }


    private func removeWaiter(_ id: Int) -> Waiter? {
        state.withLock { state in
            state.waiters
                .firstIndex { $0.id == id }
                .map { state.waiters.remove(at: $0) }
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
        let timeout = TimeAmount(connectTimeout)
        // On the event loop, or the server's greeting can arrive before the driver's handlers are in place
        return try await eventLoop
            .flatSubmit { [configuration, logger] in
                let connecting = MySQLConnection.connect(to: address, username: configuration.username, database: configuration.database ?? configuration.username, password: configuration.password, tlsConfiguration: configuration.tlsConfiguration, enforceTLS: true, logger: logger, on: eventLoop)
                let promise = eventLoop.makePromise(of: MySQLConnection.self)
                // mysql-nio reads and writes dates as UTC whatever the session's time zone is
                connecting
                    .flatMap { connection in
                        connection
                            .simpleQuery("SET time_zone = '+00:00', NAMES utf8mb4")
                            .map { _ in connection }
                    }
                    .cascade(to: promise)
                eventLoop.scheduleTask(in: timeout) {
                    promise.fail(ChannelError.connectTimeout(timeout))
                }
                // mysql-nio can leave a connect pending for good; a connection that arrives after the timeout, or whose session statement failed, is closed
                promise.futureResult.whenFailure { _ in
                    connecting.whenSuccess { connection in
                        connection.close().whenComplete { _ in _ = connection }
                    }
                }
                return promise.futureResult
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
    private let waitTimeout: Duration
    private let connectTimeout: Duration
    private let logger: Logger
    private let state = Mutex(State())
    private let lastWaiterID = Atomic(0)
}
