//
//  HTTPRouter.swift
//  NIOJet
//
//  Created by Hovik Melikyan on 09.03.24.
//

import Foundation
import NIO
import NIOHTTP1


internal struct HTTPRouter<Globals: HTTPServerGlobals> {

    enum Callback {
        typealias GetCallback = @Sendable (_ request: HTTPRequest<Globals>) async throws -> Encodable
        typealias JSONCallback = @Sendable (_ request: HTTPRequest<Globals>, _ object: Decodable) async throws -> Encodable

        case get(callback: GetCallback)
        case jsonBody(type: Decodable.Type, callback: JSONCallback)
    }


    mutating func add(method: HTTPMethod, path: String, callback: Callback) {
        if routes[method] == nil {
            routes[method] = MethodRoutes()
        }

        if path.hasPrefix("/") {
            routes[method]!.addLiteral(path, callback: callback)
        }
        else if path.hasPrefix("^") {
            routes[method]!.addPattern(path, callback: callback)
        }
        else {
            fatalError("Pattern should start with '/' or '^' (\(path))")
        }
    }


    func route(globals: Globals, eventLoop: EventLoop, requestHead: HTTPRequestHead, requestData: ByteBuffer?) async throws -> HTTPResponse {
        do {
            guard let (path, queryItems) = requestHead.uri.pathAndQuery else { throw ErrorResponse.badRequest(message: "Malformed request URI") }
            let (callback, matchGroups) = try match(method: requestHead.method, path: path)
            let request = HTTPRequest(globals: globals, eventLoop: eventLoop, requestHead: requestHead, requestData: requestData, requestPath: path, queryItems: queryItems, matchGroups: matchGroups)

            switch callback {

                case .get(callback: let callback):
                    return HTTPResponse(object: try await callback(request))

                case .jsonBody(type: let type, callback: let callback):
                    guard let requestData else {
                        throw ErrorResponse.badRequest(message: "Invalid request body: \(String(describing: type)) expected")
                    }

                    let object: Decodable
                    do {
                        object = try type.jsonDecode(from: requestData)
                    }

                    // JSON decoding error:
                    catch let error as DecodingError {
                        var descr: String
                        switch error {
#if DEBUG
                            case DecodingError.dataCorrupted(let context), DecodingError.keyNotFound(_, let context), DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
                                descr = "\(context.debugDescription) \(context.codingPath.map { $0.stringValue })"
#endif
                            default:
                                descr = error.localizedDescription
                        }
                        throw ErrorResponse.badRequest(message: "JSON error: \(descr)")
                    }

                    return HTTPResponse(object: try await callback(request, object))
            }
        }
        // The connection closed while the handler was running: nobody to answer, nothing to report
        catch where Task.isCancelled {
            throw error
        }
        catch {
            return HTTPResponse(error: error as? ErrorResponse ?? .internal(message: error.localizedDescription))
        }
    }


    // MARK: - private part

    private typealias RouteMatch = (callback: Callback, groups: [Substring])

    private var routes: [HTTPMethod: MethodRoutes] = [:]


    private func match(method: HTTPMethod, path: String) throws -> RouteMatch {
        if let match = routes[method == .HEAD ? .GET : method]?.match(path: path) {
            return match
        }
        if routes.values.contains(where: { $0.match(path: path) != nil }) {
            throw ErrorResponse.methodNotAllowed()
        }
        throw ErrorResponse.notFound()
    }


    private struct MethodRoutes {
        private var literals: [String: Callback] = [:]
        private var patterns: [(regex: NSRegularExpression, callback: Callback)] = []

        mutating func addLiteral(_ path: String, callback: Callback) {
            if literals[path] != nil {
                fatalError("Duplicate literal path (\(path))")
            }
            literals[path] = callback
        }

        mutating func addPattern(_ pattern: String, callback: Callback) {
            do {
                let re = try NSRegularExpression(pathPattern: pattern)
                if patterns.contains(where: { $0.regex.pattern == pattern }) {
                    fatalError("Duplicate pattern (\(pattern))")
                }
                patterns.append((re, callback))
            }
            catch {
                fatalError("Regular expression error (\(pattern)): \(error.localizedDescription)")
            }
        }

        func match(path: String) -> RouteMatch? {
            if let callback = literals[path] {
                return RouteMatch(callback: callback, groups: [])
            }
            else {
                // TODO: how can linear search of RE patterns be improved?
                let range = NSRange(path.startIndex..., in: path)
                for (pattern, callback) in patterns {
                    if let match = pattern.matchPath(path, range: range) {
                        return RouteMatch(callback: callback, groups: match)
                    }
                }
            }
            return nil
        }
    }
}


extension HTTPMethod: @retroactive Hashable { }


private extension NSRegularExpression {

    convenience init(pathPattern: String) throws {
        try self.init(pattern: pathPattern, options: .caseInsensitive)
    }

    func matchPath(_ path: String, range: NSRange) -> [Substring]? {
        let match = firstMatch(in: path, options: [.anchored], range: range)
        return match.map { match in
            (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: path).map { path[$0] } ?? ""
            }
        }
    }
}


private extension Decodable {

    static func jsonDecode(from: ByteBuffer, dateDecodingStrategy: JSONDecoder.DateDecodingStrategy = .iso8601) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = dateDecodingStrategy
        return try decoder.decode(self, from: from)
    }
}


private extension String {

    // A request URI is a path, not a URL: alone, "//x/place" is read as host "x" and path "/place", so a scheme and a host go in front.
    // Not encoding invalid characters: with one in the URI, the default returns path and query with no %XX decoded
    var pathAndQuery: (String, [String: String])? {
        guard hasPrefix("/"), let comps = URLComponents(string: "http://localhost" + self, encodingInvalidCharacters: false) else { return nil }
        return (comps.path, comps.queryItems?.reduce(into: [:]) { $0[$1.name] = $1.value } ?? [:])
    }
}
