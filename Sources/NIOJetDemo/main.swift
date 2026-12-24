//
//  main.swift
//  NIOJetDemo
//
//  Created by Hovik Melikyan on 08.03.24.
//

import Foundation
import NIOJet


struct Version: Encodable {
    let version: String
}


struct Quote: Codable {
    var id: Int
    var text: String
    var author: String?
    var createdAt: Date
}


func runServer() async throws {
#if DEBUG
    let configPath = URL(string: "../../etc/demo.conf", relativeTo: URL(fileURLWithPath: #filePath))!.path
#else
    let configPath: String = ConfigFile.defaultFile(named: "demo.conf")
#endif

    let globals = try Globals(path: configPath)

    try await HTTPServer(globals: globals)

        .get(path: "/version") { _ in
            Version(version: Globals.versionString)
        }

        .get(path: "/quotes") { request in
            try await request.withDBConnection { conn in
                try await conn.getQuotes()
            }
        }

        .get(path: "^/quotes/([0-9]+)$") { request in
            try await request.withDBConnection { conn in
                guard let quote = try await conn.getQuote(id: request.matchInt64(1)) else {
                    throw ErrorResponse.notFound()
                }
                return quote
            }
        }

        .run()
}


do {
    try await runServer()
}
catch {
    Log.error(error.localizedDescription)
    exit(1)
}
