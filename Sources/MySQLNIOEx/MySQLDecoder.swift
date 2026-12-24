//
//  MySQLDecoder.swift
//  MySQLNIOEx
//
//  Created by Hovik Melikyan on 09.03.24.
//

import Foundation
import NIOFoundationCompat
import MySQLNIO


public struct MySQLDecoder {

    public init() { }

    public func decode<T: Decodable>(_ type: T.Type, from row: MySQLRow) throws -> T {
        try decode(type, from: [row])[0]
    }

    // Rows of one result, which share their columns: the names are looked up once
    func decode<T: Decodable>(_ type: T.Type, from rows: [MySQLRow]) throws -> [T] {
        guard let first = rows.first else { return [] }
        let columnIndexes = Dictionary(first.columnDefinitions.enumerated().map { ($1.name, $0) }, uniquingKeysWith: { $1 })
        return try rows.map {
            try T(from: DecoderImpl(row: $0, columnIndexes: columnIndexes))
        }
    }
}


// MARK: - MySQL Row Decoder Implementation

private struct DecoderImpl: Decoder {

    let row: MySQLRow
    let columnIndexes: [String: Int]

    var codingPath: [CodingKey] = []
    var userInfo: [CodingUserInfoKey: Any] = [:]

    func container<Key>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> where Key : CodingKey {
        KeyedDecodingContainer(KeyedContainer(impl: self))
    }

    func unkeyedContainer() throws -> UnkeyedDecodingContainer {
        throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "Array decoding is not supported"))
    }

    func singleValueContainer() throws -> SingleValueDecodingContainer {
        throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "Single value decoding is not supported"))
    }
}


// MARK: - KeyedDecodingContainer

private struct KeyedContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {

    var impl: DecoderImpl
    var codingPath: [CodingKey] { impl.codingPath }
    var allKeys: [Key] { impl.columnIndexes.keys.compactMap { Key(stringValue: $0) } }


    private func getData(forKey key: Key) throws -> MySQLData {
        guard let index = impl.columnIndexes[key.stringValue], impl.row.values.indices.contains(index) else {
            throw keyNotFound(key)
        }
        let column = impl.row.columnDefinitions[index]
        return .init(type: column.columnType, format: impl.row.format, buffer: impl.row.values[index], isUnsigned: column.flags.contains(.COLUMN_UNSIGNED))
    }

    func contains(_ key: Key) -> Bool {
        impl.columnIndexes[key.stringValue] != nil
    }

    func decodeNil(forKey key: Key) throws -> Bool {
        let data = try getData(forKey: key)
        return data.type == .null || data.buffer == nil
    }

    // Also stands for the protocol's decode() of each plain type
    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        try SingleValueDecoder(data: getData(forKey: key), key: key).decode(type)
    }

    func nestedContainer<NestedKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws -> KeyedDecodingContainer<NestedKey> where NestedKey : CodingKey {
        throw notSupported(key)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> UnkeyedDecodingContainer {
        throw notSupported(key)
    }

    func superDecoder() throws -> Decoder {
        throw notSupported()
    }

    func superDecoder(forKey key: Key) throws -> Decoder {
        throw notSupported(key)
    }


    // MARK: Error creation shortcuts

    private func keyNotFound(_ key: Key) -> DecodingError {
        DecodingError.keyNotFound(key, .init(
            codingPath: codingPath + [key], debugDescription: "No value associated with key \(key) (\"\(key.stringValue)\")."
        ))
    }

    private func notSupported(_ key: Key) -> DecodingError {
        DecodingError.dataCorrupted(.init(
            codingPath: codingPath + [key], debugDescription: "Decoding for \(key) not supported or data corrupted."
        ))
    }

    private func notSupported() -> DecodingError {
        DecodingError.dataCorrupted(.init(
            codingPath: codingPath, debugDescription: "Decoding operation not supported or data corrupted."
        ))
    }
}


// MARK: - Single Value (MySQLData) Decoder Implementation

// Decodes one column: a plain type directly, an enum or a property wrapper such as NullCodable through its own init(from:)

private struct SingleValueDecoder: Decoder, SingleValueDecodingContainer {

    var data: MySQLData
    var key: CodingKey
    var codingPath: [CodingKey] { [key] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> where Key : CodingKey {
        throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "Keyed decoding is not supported"))
    }

    func unkeyedContainer() throws -> UnkeyedDecodingContainer {
        throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "Array decoding is not supported"))
    }

    func singleValueContainer() throws -> SingleValueDecodingContainer {
        self
    }

    @inline(__always)
    private func ensure<T>(_ value: T?) throws -> T {
        guard let value else {
            throw typeMismatch(T.self, "Expected to decode \(T.self) but found \(data.typeName) instead.")
        }
        return value
    }

    func decodeNil() -> Bool { data.type == .null || data.buffer == nil }

    func decode<T>(_ type: T.Type) throws -> T where T : Decodable {
        switch type {
            case is String.Type: return try ensure(data.string) as! T
            case is Int.Type: return try ensure(data.int) as! T
            case is Bool.Type: return try ensure(data.bool) as! T
            case is Date.Type: return try ensure(data.date) as! T
            case is Double.Type: return try ensure(data.double) as! T
            case is Int64.Type: return try ensure(data.int64) as! T
            case is UUID.Type: return try ensure(data.uuid) as! T
            case is Decimal.Type: return try ensure(data.decimal) as! T
            case is Data.Type: return try ensure(data.data) as! T
            case is Float.Type: return try ensure(data.float) as! T
            case is Int32.Type: return try ensure(data.int32) as! T
            case is Int16.Type: return try ensure(data.int16) as! T
            case is Int8.Type: return try ensure(data.int8) as! T
            case is URL.Type: return try ensure(data.string.flatMap { URL(string: $0) }) as! T
            case is any UnsignedInteger.Type:
                throw typeMismatch(type, "Unsigned integers are not supported")
            default:
                // JSON special case
                if data.type == .json {
                    return try ensure(data.json(as: type, decoder: JSONDecoder()))
                }
                // An enum reads its raw value from here, a property wrapper its value
                return try T(from: self)
        }
    }

    private func typeMismatch(_ type: Any.Type, _ description: String) -> DecodingError {
        DecodingError.typeMismatch(type, .init(codingPath: codingPath, debugDescription: description))
    }
}


// MARK: -

private extension MySQLData {

    // mysql-nio's description stops the process for a BIGINT UNSIGNED above Int.max and for a BIT other than 0 and 1
    var typeName: String {
        buffer == nil ? "NULL" : "\(type)"
    }

    func json<Value>(as type: Value.Type, decoder: JSONDecoder) throws -> Value? where Value: Decodable {
        guard self.type == .json else {
            return nil
        }
        guard let buffer else {
            return nil
        }
        return try decoder.decode(Value.self, from: buffer)
    }

    // VARBINARY and BINARY columns arrive as varString and string, the types of VARCHAR and CHAR
    var data: Data? {
        guard [.blob, .longBlob, .mediumBlob, .tinyBlob, .varString, .string].contains(self.type) else {
            return nil
        }
        return buffer.flatMap { $0.getData(at: $0.readerIndex, length: $0.readableBytes) }
    }
}
