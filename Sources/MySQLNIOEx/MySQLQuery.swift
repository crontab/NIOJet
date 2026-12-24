import Foundation
import MySQLNIO


// A statement and its values, written as one string literal: each \(value) becomes a ? in the SQL and is sent apart from it
public struct MySQLQuery: ExpressibleByStringInterpolation, StringInterpolationProtocol, Sendable {

    public init(stringLiteral value: String) {
        sql = value
    }

    public init(stringInterpolation: MySQLQuery) {
        self = stringInterpolation
    }

    public init(literalCapacity: Int, interpolationCount: Int) { }

    public mutating func appendLiteral(_ literal: String) {
        sql += literal
    }

    public mutating func appendInterpolation(_ value: (some MySQLQueryValue)?) {
        sql += "?"
        binds.append(value?.mysqlData ?? .null)
    }

    public mutating func appendInterpolation(_ value: Date?) throws {
        appendInterpolation(try value.map { try MySQLData(checkedDate: $0) })
    }

    public mutating func appendInterpolation(_ value: Substring?) {
        appendInterpolation(value.map { String($0) })
    }

    public mutating func appendInterpolation(_ value: Data?) {
        appendInterpolation(value.map { MySQLData(data: $0) })
    }

    // An enum goes as its raw value
    public mutating func appendInterpolation<T: RawRepresentable>(_ value: T?) where T.RawValue: MySQLQueryValue {
        appendInterpolation(value?.rawValue)
    }

    public mutating func appendInterpolation(json value: (some Encodable)?) throws {
        appendInterpolation(try value.map { try MySQLData(json: $0) })
    }

    public mutating func appendInterpolation(_ query: MySQLQuery) {
        sql += query.sql
        binds += query.binds
    }

    public mutating func appendInterpolation(assignments result: MySQLEncoderResult) {
        sql += result.assignments
        binds += result.values
    }

    // SQL text as it is: never anything that came from outside
    public mutating func appendInterpolation(raw sql: String) {
        self.sql += sql
    }

    private(set) var sql = ""
    private(set) var binds: [MySQLData] = []
}


// What a \(value) accepts. mysql-nio's own list also has the unsigned integers, which it converts through Int: above Int.max that stops the process
public protocol MySQLQueryValue: MySQLDataConvertible { }
extension String: MySQLQueryValue { }
extension Int: MySQLQueryValue { }
extension Int8: MySQLQueryValue { }
extension Int16: MySQLQueryValue { }
extension Int32: MySQLQueryValue { }
extension Int64: MySQLQueryValue { }
extension Bool: MySQLQueryValue { }
extension Double: MySQLQueryValue { }
extension Float: MySQLQueryValue { }
extension Decimal: MySQLQueryValue { }
extension UUID: MySQLQueryValue { }
extension MySQLData: MySQLQueryValue { }


public enum MySQLQueryError: Error {
    case tooLarge
    case dateOutOfRange
}


extension MySQLData {

    // MySQL holds the years 0 to 9999; outside of them mysql-nio can stop the process
    init(checkedDate date: Date) throws {
        guard (-62_167_219_200 ..< 253_402_300_800).contains(date.timeIntervalSince1970) else {
            throw MySQLQueryError.dateOutOfRange
        }
        // mysql-nio gets the fraction of a second wrong before 1970, so it is given whole seconds and the microsecond is set here
        let seconds = date.timeIntervalSince1970.rounded(.down)
        var time = MySQLTime(date: Date(timeIntervalSince1970: seconds))
        time.microsecond = UInt32((date.timeIntervalSince1970 - seconds) * 1_000_000)
        self.init(time: time)
    }

    init(data: Data) {
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)
        self.init(type: .blob, format: .binary, buffer: buffer, isUnsigned: false)
    }
}
