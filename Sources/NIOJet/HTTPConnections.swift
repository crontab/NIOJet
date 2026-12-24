import Synchronization
import NIO


final class HTTPConnections: Sendable {

    struct ShutdownEvent {}


    // Read for every response, hence outside the lock
    var isShuttingDown: Bool {
        shuttingDown.load(ordering: .relaxed)
    }


    func listen(_ listener: Channel) {
        state.withLock { state in
            state.listener = listener
        }
        if isShuttingDown {
            listener.close(promise: nil)
        }
    }


    func insert(_ channel: Channel) {
        state.withLock { state in
            state.channels[ObjectIdentifier(channel)] = channel
        }
        if isShuttingDown {
            channel.close(promise: nil)
        }
    }


    func remove(_ channel: Channel) {
        let shutdownPromise = state.withLock { state in
            state.channels[ObjectIdentifier(channel)] = nil
            return state.takeShutdownPromise()
        }
        shutdownPromise?.succeed()
    }


    // The promise is completed when no connection is left. The flag is set before the lock is taken: a listener or a connection that
    // arrives later either is in the lock's snapshot or sees the flag and closes itself
    func shutdown(promise: EventLoopPromise<Void>) {
        guard !shuttingDown.exchange(true, ordering: .relaxed) else { return }
        let (listener, channels, shutdownPromise) = state.withLock { state in
            state.shutdownPromise = promise
            return (state.listener, Array(state.channels.values), state.takeShutdownPromise())
        }
        listener?.close(promise: nil)
        for channel in channels {
            channel.pipeline.fireUserInboundEventTriggered(ShutdownEvent())
        }
        shutdownPromise?.succeed()
    }


    // Ends a shutdown that takes too long: closes what is still open and completes the promise without waiting for the handlers that still run
    func close() {
        let (channels, shutdownPromise) = state.withLock { state in
            defer {
                state.shutdownPromise = nil
            }
            return (Array(state.channels.values), state.shutdownPromise)
        }
        guard let shutdownPromise else { return }
        Log.warning("Shutdown timeout, closing \(channels.count) connections.")
        for channel in channels {
            channel.close(promise: nil)
        }
        shutdownPromise.succeed()
    }


    // MARK: - private part

    private struct State {
        var listener: Channel?
        var channels: [ObjectIdentifier: Channel] = [:]
        var shutdownPromise: EventLoopPromise<Void>?

        mutating func takeShutdownPromise() -> EventLoopPromise<Void>? {
            guard channels.isEmpty else { return nil }
            defer {
                shutdownPromise = nil
            }
            return shutdownPromise
        }
    }

    private let state = Mutex(State())
    private let shuttingDown = Atomic(false)
}
