//
//  Database.swift
//  NIOJetDemo
//
//  Created by Hovik Melikyan on 09.03.24.
//

import Foundation
import NIOJet
import MySQLNIOEx


extension HTTPRequest<Globals> {

    // Convenience shortcut for request handlers
    func withDBConnection<Result>(_ closure: (MySQLConnection) async throws -> Result) async throws -> Result {
        do {
            return try await globals.dbPool.withConnection(closure)
        }
        catch is MySQLConnectionPoolError {
            throw ErrorResponse.serviceUnavailable()
        }
    }


    func withDBTransaction<Result>(_ closure: (MySQLConnection) async throws -> Result) async throws -> Result {
        do {
            return try await globals.dbPool.withTransaction(closure)
        }
        catch is MySQLConnectionPoolError {
            throw ErrorResponse.serviceUnavailable()
        }
    }
}


// All literal SQL lives here, behind functions with descriptive names
extension MySQLConnection {

    func getQuotes() async throws -> [Quote] {
        try await query(type: Quote.self, "SELECT * FROM quotes")
    }


    func getQuote(id: Int64) async throws -> Quote? {
        try await query(type: Quote.self, "SELECT * FROM quotes WHERE id = \(id)").first
    }


    func addQuote(_ newQuote: NewQuote) async throws -> Int64 {
        try await Int64(insert("INSERT INTO quotes SET \(assignments: MySQLEncoder().encode(newQuote))"))
    }
}
