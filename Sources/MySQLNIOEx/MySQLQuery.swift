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

    public mutating func appendInterpolation(_ value: (some MySQLDataConvertible)?) {
        sql += "?"
        binds.append(value?.mysqlData ?? .null)
    }

    public mutating func appendInterpolation(_ value: (some UnsignedInteger & MySQLDataConvertible)?) {
        appendInterpolation(value.map { MySQLData(unsigned: $0) })
    }

    public mutating func appendInterpolation(_ value: Date?) throws {
        appendInterpolation(try value.map { try MySQLData(checkedDate: $0) })
    }

    public mutating func appendInterpolation(_ value: Substring?) {
        appendInterpolation(value.map { String($0) })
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

    // mysql-nio converts an integer through Int, which stops the process for an unsigned one above Int.max
    init(unsigned value: some UnsignedInteger) {
        self.init(type: .longlong, buffer: ByteBuffer(integer: UInt64(value), endianness: .little), isUnsigned: true)
    }
}
