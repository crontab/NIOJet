//
//  Globals.swift
//  NIOJetDemo
//
//  Created by Hovik Melikyan on 08.03.24.
//

import Foundation
import NIO
import NIOJet
import MySQLNIOEx


final class Globals: HTTPServerGlobals {

    // Protocol implementation
    let bindAddress: SocketAddress
    let maxHTTPBody: Int

    // Demo project-sepcific globals
    // AsyncKit's pool guards its state with a lock but isn't marked Sendable
    nonisolated(unsafe) let dbPool: EventLoopGroupConnectionPool<MySQLConnectionSource>


    init(path: String) throws {
        let file = try ConfigFile(path: path, require: true)

        if let host = file["main", "bind_host"] {
            self.bindAddress = try SocketAddress.makeAddressResolvingHost(host, port: file["main", "bind_port", 8080])
        }
        else if let sock = file["main", "bind_socket"] {
            self.bindAddress = try SocketAddress(unixDomainSocketPath: file.resolvePath(sock))
        }
        else {
            self.bindAddress = try SocketAddress.makeAddressResolvingHost("localhost", port: 8080)
        }

        self.maxHTTPBody = file["main", "max_http_body", 1_000_000]

        // NB: the number of connections per event loop is 1 by default; can be changed below
        // The pool must be on the server's event loops (NIO's singleton group): withDBConnection() picks it by the request's event loop
        let source = MySQLConnectionSource(configuration: file.dbConfig(section: "db_main"))
        self.dbPool = EventLoopGroupConnectionPool(source: source, maxConnectionsPerEventLoop: 1, logger: Log.shared, on: MultiThreadedEventLoopGroup.singleton)
    }


    func shutdown() async {
        try? await dbPool.shutdownAsync()
    }


    static var versionString: String {
        NIOJetVersion + (isDebug ? " (DEBUG)" : "")
    }


    static var isDebug: Bool {
#if DEBUG
        true
#else
        false
#endif
    }
}


private extension ConfigFile {

    func dbConfig(section: String) -> MySQLConfiguration {
        if let dbHost = self[section, "host"] {
            return MySQLConfiguration(
                hostname: dbHost,
                port: self[section, "port", 3306],
                username: self[section, "user", ""],
                password: self[section, "password", ""],
                database: self[section, "database", ""],
                tlsConfiguration: nil)
        }
        else if let dbSocket = self[section, "socket"] {
            return MySQLConfiguration(
                unixDomainSocketPath: self.resolvePath(dbSocket),
                username: self[section, "user", ""],
                password: self[section, "password", ""],
                database: self[section, "database", ""])
        }
        else {
            fatalError("DB configuration is not defined in the config file")
        }
    }
}
