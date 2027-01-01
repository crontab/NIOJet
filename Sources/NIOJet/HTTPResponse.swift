//
//  HTTPResponse.swift
//  NIOJet
//
//  Created by Hovik Melikyan on 08.03.24.
//

import Foundation
import NIO
import NIOHTTP1
import NIOFoundationCompat


// MARK: - HTTPResponse

public struct HTTPResponse {
    public typealias Body = (_ write: (ByteBuffer) async throws -> Void) async throws -> Void

    let status: Int
    let headers: HTTPHeaders
    let body: Body?
    private let object: Encodable?


    public init(status: Int = 200, headers: HTTPHeaders, body: @escaping Body) {
        self.status = status
        self.headers = headers
        self.body = body
        self.object = nil
    }


    init<T: Encodable>(status: Int = 200, object: T?) {
        self.status = status
        self.headers = [:]
        self.body = nil
        self.object = object
    }


    init(error: ErrorResponse) {
        self.init(status: error.status, object: error)
    }


    func encode(version: HTTPVersion, allocator: ByteBufferAllocator) throws -> (head: HTTPResponseHead, body: ByteBuffer?) {
        let body = try object?.jsonEncode(allocator: allocator)
        var head = HTTPResponseHead(version: version, status: .init(statusCode: status))
        head.headers.replaceOrAdd(name: "content-length", value: String(body?.writerIndex ?? 0))
        head.headers.replaceOrAdd(name: "content-type", value: "application/json")
        return (head, body)
    }
}


// MARK: - ErrorResponse

public struct ErrorResponse: Encodable, LocalizedError {
    public let status: Int
    public let code: String
    public let message: String?


    public init(status: Int, code: String, message: String? = nil) {
        self.status = status
        self.code = code
        self.message = message
    }


    public var errorDescription: String? {
        "\(message ?? "Error") (\(status) \(code))"
    }


    // Frequently used responses:

    public static func badRequest(message: String? = nil) -> ErrorResponse {
        Self(status: 400, code: "invalid_request", message: message)
    }


    public static func unauthorized(message: String? = nil) -> ErrorResponse {
        Self(status: 401, code: "unauthorized", message: message)
    }


    public static func forbidden(message: String? = nil) -> ErrorResponse {
        Self(status: 403, code: "forbidden", message: message)
    }


    public static func notFound(message: String? = nil) -> ErrorResponse {
        Self(status: 404, code: "not_found", message: message)
    }


    public static func methodNotAllowed(message: String? = nil) -> ErrorResponse {
        Self(status: 405, code: "invalid_method", message: message)
    }


    public static func conflict(message: String? = nil) -> ErrorResponse {
        Self(status: 409, code: "conflict", message: message)
    }


    public static func payloadTooLarge(message: String? = nil) -> ErrorResponse {
        Self(status: 413, code: "payload_too_large", message: message)
    }


    public static func `internal`(_ error: Error) -> ErrorResponse {
        let message = "Internal error \(internalCode(error))"
        let details = "\(message), \(error.localizedDescription)"
        Log.error(details)
#if DEBUG
        return Self(status: 500, code: "internal_error", message: details)
#else
        return Self(status: 500, code: "internal_error", message: message)
#endif
    }


    // By the module that declares the error's type
    private static func internalCode(_ error: Error) -> Int {
        switch String(reflecting: type(of: error)).prefix(while: { $0 != "." }) {
            case "NIOCore", "NIOPosix", "NIOSSL": 1000
            case "MySQLNIO", "MySQLNIOEx": 2000
            default: 3000
        }
    }


    public static func notImpl(message: String? = nil) -> ErrorResponse {
        Log.error("Not implemented, \(message ?? "-")")
        return Self(status: 501, code: "not_implemented", message: message ?? "Feature not implemented yet")
    }


    public static func serviceUnavailable(message: String? = nil) -> ErrorResponse {
        Self(status: 503, code: "service_unavailable", message: message)
    }
}


private extension Encodable {

    func jsonEncode(allocator: ByteBufferAllocator) throws -> ByteBuffer {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
#if DEBUG
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
#else
        encoder.outputFormatting = [.withoutEscapingSlashes]
#endif
        var buffer = try encoder.encodeAsByteBuffer(self, allocator: allocator)
#if DEBUG
        buffer.writeString("\n")
#endif
        return buffer
    }
}
