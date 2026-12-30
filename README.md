# NIOJet
### The simplest possible HTTP server framework built on SwiftNIO

NIOJet is a small framework for writing JSON API servers in Swift, based on [SwiftNIO](https://github.com/apple/swift-nio) and Swift's Structured Concurrency (`async/await`). It runs on Linux and macOS.

There are two libraries in the package:

- `NIOJet`, the HTTP server. Your request handlers take and return `Codable` objects, and NIOJet takes care of HTTP, JSON, error responses and graceful shutdown.
- `MySQLNIOEx`, an optional MySQL layer with a connection pool. You write your queries in plain SQL and get the rows back as your own structs.

Together they are under 2,000 lines of Swift 6 code, which you can read in one sitting, or have your AI digest in one go. And that's the point.


## A complete server

```swift
import NIOJet

struct Globals: HTTPServerGlobals {
    let bindAddress: SocketAddress
    let maxHTTPBody = 1_000_000

    func shutdown() async { }
}

struct Greeting: Encodable {
    let message: String
}

let globals = try Globals(bindAddress: SocketAddress(ipAddress: "127.0.0.1", port: 8080))

try await HTTPServer(globals: globals)

    .get(path: "/hello") { request in
        Greeting(message: "Hello, \(request.queryItem("name"))!")
    }

    .run()
```

Put this in your `main.swift`, launch it with `swift run` and try:

```
$ curl 'http://localhost:8080/hello?name=world'
{
  "message" : "Hello, world!"
}
```

`Globals` is your own type. The server takes from it the address to listen on and the maximum size of a request body; the rest is up to you: this is the place for everything your handlers share, such as a database connection pool. Handlers can access it via `request.globals`.


## Working with a database

Suppose you have a MySQL table called `quotes` and these structures, one for the stored quotes and one for adding new ones:

```swift
import MySQLNIOEx

struct Quote: Codable {
    var id: Int64
    var text: String
    var author: String?
}

struct NewQuote: Codable {
    var text: String
    var author: String?
}
```

It's best to keep all your SQL in one place, in functions with descriptive names:

```swift
extension MySQLConnection {

    func getQuote(id: Int64) async throws -> Quote? {
        try await query(type: Quote.self, "SELECT * FROM quotes WHERE id = \(id)").first
    }

    func addQuote(_ newQuote: NewQuote) async throws -> Int64 {
        try await Int64(insert("INSERT INTO quotes SET \(assignments: MySQLEncoder().encode(newQuote))"))
    }
}
```

Note that these queries aren't ordinary strings: each `\(value)` is sent to MySQL separately from the SQL text, as a parameter, so there's nothing to escape.

Now you can add routes that use these functions:

```swift
    .get(path: "^/quotes/([0-9]+)$") { request in
        try await request.globals.dbPool.withConnection { conn in
            guard let quote = try await conn.getQuote(id: request.matchInt64(1)) else {
                throw ErrorResponse.notFound()
            }
            return quote
        }
    }

    .post(path: "/quotes", type: NewQuote.self) { request, newQuote in
        try await request.globals.dbPool.withTransaction { conn in
            let id = try await conn.addQuote(newQuote)
            return try await conn.getQuote(id: id)
        }
    }
```

A path that starts with `/` is matched as is, while one that starts with `^` is a regular expression; `request.matchInt64(1)` returns its first group as a number. The body of the POST request is decoded into `NewQuote` before your handler is called, and if it doesn't fit, the client gets a 400 response.

The connection pool is created in `Globals`, [like shown in the demo](Sources/NIOJetDemo/Globals.swift).


## Streaming

A handler can also send its response piece by piece, e.g. as server-sent events:

```swift
    .postStream(path: "/countdown", type: Int.self) { request, start in
        HTTPResponse(headers: ["content-type": "text/event-stream"]) { write in
            for number in stride(from: start, through: 0, by: -1) {
                try await write(ByteBuffer(string: "data: \(number)\n\n"))
                try await Task.sleep(for: .seconds(1))
            }
        }
    }
```

The handler returns the headers and a closure that writes the response; each `write()` waits until its piece has been sent. An error thrown by the handler itself is sent to the client as usual, while an error inside the closure cuts the stream short, and the client can see that it isn't complete. If the client disconnects, the closure is cancelled, too.

Behind nginx, streams need two settings, otherwise it holds the pieces back:

- `proxy_http_version 1.1;` for the connection to NIOJet. This is the default only since nginx 1.29.7. Over HTTP/1.0, a stream that was cut short would also look complete to the client.
- `http2 on;` for the connections from clients. Over HTTP/1.1, a stream that was cut short would also look complete to Apple's `URLSession`.

For clients that don't support HTTP/2, add `proxy_buffering off;`.


## Main methods

### HTTPServer

- `get()`, `post()`, `put()`, `patch()` and `delete()` add a route. A handler can return any `Encodable` object, which is sent to the client as JSON.
- `postStream()` adds a POST route with a [streamed response](#streaming).
- `run()` starts the server. When the process receives SIGTERM or SIGINT, the server stops accepting connections, finishes the requests in progress, calls `shutdown()` on your globals, and only then `run()` returns.

To return an error, throw an `ErrorResponse` in your handler, e.g. `.notFound()`, `.unauthorized()` or `.conflict(message: "This name is taken")`. Any other error is logged, and the client gets a 500 response. If the client disconnects without waiting for the response, the handler's task is cancelled.

### HTTPRequest

- `queryItem()` returns a query parameter, `requestHeader()` a header, `match()` and `matchInt64()` a group of the route's regular expression.

### MySQLConnectionPool

- `withConnection()` lends your closure a connection from the pool.
- `withTransaction()` does the same within a transaction, which is rolled back if your closure throws an error.

### MySQLConnection

- `query(type:)` returns an array of objects of a given type, one for each row.
- `firstValue()` returns a single value, e.g. for `SELECT COUNT(*) FROM quotes`.
- `insert()` returns the ID of the new row, and `update()` the number of affected rows.


## Demo

All this is shown better in the [demo](Sources/NIOJetDemo), a small server with a database and a config file. To try it, create the database with [`demo-init.sql`](Sources/NIOJetDemo/demo-init.sql), copy `etc/demo.conf-default` to `etc/demo.conf`, then run:

```
swift run NIOJetDemo
```

and open http://localhost:8080/quotes


## Building and linking

NIOJet requires Swift 6.4, and macOS 15 or later if you are on a Mac. Add the package to your `Package.swift`:

```swift
.package(url: "https://github.com/crontab/NIOJet.git", from: "2.0.0")
```

and then the libraries to your target:

```swift
.product(name: "NIOJet", package: "NIOJet"),
.product(name: "MySQLNIOEx", package: "NIOJet")
```

NIOJet speaks plain HTTP/1.1 and is meant to run behind nginx, which takes care of HTTPS, HTTP/2 and slow clients.

Enjoy your coding!


## Authors

NIOJet is developed by [Hovik Melikyan](https://github.com/crontab).
