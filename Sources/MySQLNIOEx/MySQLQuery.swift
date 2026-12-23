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

    // mysql-nio converts an integer through Int, which stops the process for an unsigned one above Int.max
    public mutating func appendInterpolation(_ value: (some UnsignedInteger & MySQLDataConvertible)?) {
        appendInterpolation(value.map { MySQLData(type: .longlong, buffer: ByteBuffer(integer: UInt64($0), endianness: .little), isUnsigned: true) })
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
}
