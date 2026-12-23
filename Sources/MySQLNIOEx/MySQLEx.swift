//
//  MySQLEx.swift
//  MySQLNIOEx
//
//  Created by Hovik Melikyan on 09.03.24.
//

import MySQLNIO


public extension MySQLConnection {

    func query<T: Decodable>(type: T.Type, _ query: MySQLQuery) async throws -> [T] {
        try await run(query).rows.map {
            try MySQLDecoder().decode(type, from: $0)
        }
    }


    // With a String in place of the literal this is mysql-nio's own query(): not awaited, and the compiler only warns
    func query(_ query: MySQLQuery) async throws -> [MySQLRow] {
        try await run(query).rows
    }


    func firstValue(_ query: MySQLQuery) async throws -> MySQLData? {
        try await run(query).rows.first?.value(at: 0)
    }


    func queryNoResult(_ query: MySQLQuery) async throws -> Void {
        _ = try await run(query)
    }


    func insert(_ query: MySQLQuery) async throws -> Int {
        try await run(query).lastInsertID
    }


    func update(_ query: MySQLQuery) async throws -> Int {
        try await run(query).affectedRows
    }


    func simpleQuery(_ sql: String) async throws -> Void {
        try checkSize(sql.utf8.count)
        _ = try await onEventLoop { $0.simpleQuery(sql) }
    }


    // MARK: Transaction

    func transaction<T>(_ closure: () async throws -> T) async throws -> T {
        try await simpleQuery("START TRANSACTION")
        do {
            let result = try await closure()
            try await simpleQuery("COMMIT")
            return result
        }
        catch {
            do {
                try await simpleQuery("ROLLBACK")
            }
            catch {
                // Its transaction may still be open: close, so that the pool drops it
                try? await close().get()
            }
            throw error
        }
    }
}


public extension MySQLConnectionPool {

    func withTransaction<Result>(_ closure: (MySQLConnection) async throws -> Result) async throws -> Result {
        try await withConnection { connection in
            try await connection.transaction {
                try await closure(connection)
            }
        }
    }
}


// MARK: - Private extensions

private extension MySQLConnection {

    func run(_ query: MySQLQuery) async throws -> (rows: [MySQLRow], lastInsertID: Int, affectedRows: Int) {
        // 8 bytes a value for what mysql-nio adds to it: its type, its NULL bit, its length
        try checkSize(query.binds.reduce(query.sql.utf8.count) { $0 + 8 + ($1.buffer?.readableBytes ?? 0) })
        return try await onEventLoop { connection in
            let metadata = NIOLoopBoundBox<MySQLQueryMetadata?>(nil, eventLoop: connection.eventLoop)
            return connection
                .query(query.sql, query.binds, onMetadata: { metadata.value = $0 })
                .map { rows in
                    (rows, metadata.value?.lastInsertID.flatMap { Int(exactly: $0) } ?? 0, Int(metadata.value?.affectedRows ?? 0))
                }
        }
    }


    // mysql-nio does not split a packet of 16 MB and more as the protocol requires: MySQL takes the rest of the statement for commands of their own
    func checkSize(_ size: Int) throws {
        guard size < 16_000_000 else {
            logger.error("MySQL statement of \(size) bytes refused: the limit is 16 MB")
            throw MySQLQueryError.tooLarge
        }
    }


    // The driver is safe only on its connection's event loop: called from a task, a statement that meets the server closing the connection never completes
    func onEventLoop<Value: Sendable>(_ body: @escaping @Sendable (MySQLConnection) -> EventLoopFuture<Value>) async throws -> Value {
        do {
            return try await eventLoop.flatSubmit { body(self) }.get()
        }
        catch {
            switch error {
                case MySQLError.server, MySQLError.duplicateEntry, MySQLError.invalidSyntax:
                    break
                default:
                    // Not the server's reply to the statement, so the state of the connection is unknown
                    try? await close().get()
            }
            throw error
        }
    }
}


private extension MySQLRow {

    func value(at i: Int) -> MySQLData? {
        guard values.indices.contains(i), columnDefinitions.indices.contains(i) else {
            return nil
        }
        let column = columnDefinitions[i]
        return MySQLData(type: column.columnType, format: format, buffer: values[i], isUnsigned: column.flags.contains(.COLUMN_UNSIGNED))
    }
}
