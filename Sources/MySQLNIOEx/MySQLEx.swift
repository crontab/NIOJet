//
//  MySQLEx.swift
//  MySQLNIOEx
//
//  Created by Hovik Melikyan on 09.03.24.
//

import Foundation
import MySQLNIO


public extension MySQLConnection {

    func query<T: Decodable>(type: T.Type, _ sql: String, binds: [Any?]) async throws -> [T] {
        try await query(sql, binds: binds).map {
            try MySQLDecoder().decode(type, from: $0)
        }
    }


    func query(_ sql: String, binds: [Any?]) async throws -> [MySQLRow] {
        try await run(sql, binds).rows
    }


    func firstValue(_ sql: String, binds: [Any?]) async throws -> MySQLData? {
        try await query(sql, binds: binds).first?.value(at: 0)
    }


    func queryNoResult(_ sql: String, binds: [Any?]) async throws -> Void {
        _ = try await query(sql, binds: binds)
    }


    func insert(_ sql: String, binds: [Any?]) async throws -> Int {
        try await run(sql, binds).lastInsertID
    }


    func update(_ sql: String, binds: [Any?]) async throws -> Int {
        try await run(sql, binds).affectedRows
    }


    func simpleQuery(_ sql: String) async throws -> Void {
        _ = try await onEventLoop { $0.simpleQuery(sql) }
    }


    // MARK: Transaction

    func transaction<T>(_ closure: @escaping () async throws -> T) async throws -> T {
        try await simpleQuery("START TRANSACTION")
        do {
            let result = try await closure()
            try await simpleQuery("COMMIT")
            return result
        }
        catch {
            try await simpleQuery("ROLLBACK")
            throw error
        }
    }
}


// MARK: - Private extensions

private extension MySQLConnection {

    func run(_ sql: String, _ binds: [Any?]) async throws -> (rows: [MySQLRow], lastInsertID: Int, affectedRows: Int) {
        let binds = binds.map { MySQLData.from(value: $0) }
        return try await onEventLoop { connection in
            let metadata = NIOLoopBoundBox<MySQLQueryMetadata?>(nil, eventLoop: connection.eventLoop)
            return connection
                .query(sql, binds, onMetadata: { metadata.value = $0 })
                .map { rows in
                    (rows, metadata.value?.lastInsertID.map { Int($0) } ?? 0, Int(metadata.value?.affectedRows ?? 0))
                }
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


private extension MySQLData {

    static func from(value: Any?) -> Self {
        switch value {
            case let value as MySQLData: 
                value
            case let value as String:
                .init(string: value)
            case let value as Substring:
                .init(string: String(value))
            case let value as Int: 
                .init(int: value)
            case let value as Int64:
                .init(int: Int(value))
            case let value as Bool:
                .init(bool: value)
            case let value as Double:
                .init(double: value)
            case let value as Decimal:
                .init(decimal: value)
            case let value as Date:
                .init(date: value)
            case let value as Encodable:
                (try? .init(json: value)) ?? .init(type: .null, buffer: nil)
            default:
                .null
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
