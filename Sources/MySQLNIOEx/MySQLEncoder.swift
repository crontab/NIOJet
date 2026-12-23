//
//  MySQLEncoder.swift
//  MySQLNIOEx
//
//  Created by Hovik Melikyan on 09.03.24.
//

import Foundation


public struct MySQLEncoderResult {
    public fileprivate(set) var names: [String] = []
    public fileprivate(set) var values: [MySQLData] = []

    public var assignments: String { names.map { "`\($0)` = ?" }.joined(separator: ", ") }

    public var isEmpty: Bool { names.isEmpty }
}


public class MySQLEncoder {

    public init() { }

    public func encode<T: Encodable>(_ object: T) throws -> MySQLEncoderResult {
        return try EncoderImpl(codingPath: []).encode(object: object)
    }
}


// MARK: - MySQL Encoder Implementation

private class EncoderImpl: Encoder {
    var codingPath: [CodingKey]
    var userInfo: [CodingUserInfoKey: Any] = [:]
    var result: MySQLEncoderResult

    init(codingPath: [CodingKey]) {
        self.codingPath = codingPath
        self.result = MySQLEncoderResult()
    }

    func encode<T: Encodable>(object: T) throws -> MySQLEncoderResult {
        try object.encode(to: self)
        return result
    }

    func container<Key>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> where Key : CodingKey {
        KeyedEncodingContainer(KeyedContainer<Key>(impl: self))
    }

    func unkeyedContainer() -> UnkeyedEncodingContainer {
        UnkeyedContainer()
    }

    func singleValueContainer() -> SingleValueEncodingContainer {
        UnkeyedContainer()
    }
}


// MARK: - KeyedEncodingContainer

private struct KeyedContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {

    var codingPath: [CodingKey] { impl.codingPath }
    var impl: EncoderImpl

    init(impl: EncoderImpl) {
        self.impl = impl
    }

    mutating func encodeNil(forKey key: Key) throws {
        impl.result.append(name: key.stringValue, value: .null)
    }

    // Also stands for the protocol's encode() of each plain type
    mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        impl.result.append(name: key.stringValue, value: try data(value, forKey: key))
    }

    private func data<T>(_ value: T, forKey key: Key) throws -> MySQLData {
        switch value {
            case let value as String: return .init(string: value)
            case let value as Int: return .init(int: value)
            case let value as Bool: return .init(bool: value)
            case let value as Date: return try .init(checkedDate: value)
            case let value as Double: return .init(double: value)
            case let value as Int64: return .init(int: Int(value))
            case let value as UUID: return .init(uuid: value)
            case let value as Decimal: return .init(decimal: value)
            case let value as Data: return .init(data: value)
            case let value as Float: return .init(float: value)
            case let value as Int32: return .init(int: Int(value))
            case let value as Int16: return .init(int: Int(value))
            case let value as Int8: return .init(int: Int(value))
            case let value as URL: return .init(string: value.absoluteString)
            case is any UnsignedInteger:
                throw EncodingError.invalidValue(value, .init(codingPath: codingPath + [key], debugDescription: "Unsigned integers are not supported"))
            // An enum is stored as its raw value
            case let value as any RawRepresentable: return try data(value.rawValue, forKey: key)
            // Any other encodable is translated to JSON data
            case let value as any Encodable: return try .init(json: value)
            default:
                throw EncodingError.invalidValue(value, .init(codingPath: codingPath + [key], debugDescription: "Value is not encodable"))
        }
    }


    // MARK: Error creation shortcuts

    mutating func nestedContainer<NestedKey>(keyedBy keyType: NestedKey.Type, forKey key: Key) -> KeyedEncodingContainer<NestedKey> where NestedKey : CodingKey {
        preconditionFailure()
    }

    mutating func nestedUnkeyedContainer(forKey key: Key) -> UnkeyedEncodingContainer {
        preconditionFailure()
    }

    mutating func superEncoder() -> Encoder {
        preconditionFailure()
    }

    mutating func superEncoder(forKey key: Key) -> Encoder {
        preconditionFailure()
    }
}


// MARK: - UnkeyedEncodingContainer, SingleValueEncodingContainer

// Always fails as we don't support arrays and single values at the top level

private struct UnkeyedContainer: UnkeyedEncodingContainer, SingleValueEncodingContainer {

    var codingPath: [CodingKey] = []
    var count: Int = 0

    private func fail(_ value: Any) -> EncodingError {
        EncodingError.invalidValue(value, .init(codingPath: codingPath, debugDescription: "Array and single value encoding is not supported"))
    }

    func encodeNil() throws { throw fail(0) }

    func encode<T>(_ value: T) throws where T : Encodable { throw fail(value) }

    mutating func nestedContainer<NestedKey>(keyedBy keyType: NestedKey.Type) -> KeyedEncodingContainer<NestedKey> where NestedKey : CodingKey {
        preconditionFailure()
    }

    mutating func nestedUnkeyedContainer() -> UnkeyedEncodingContainer {
        preconditionFailure()
    }

    mutating func superEncoder() -> Encoder {
        preconditionFailure()
    }
}


// MARK: -

private extension MySQLEncoderResult {

    mutating func append(name: String, value: MySQLData) {
        names.append(name)
        values.append(value)
    }
}


private extension MySQLData {

    init(data: Data) {
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)
        self.init(type: .blob, format: .binary, buffer: buffer, isUnsigned: false)
    }
}
