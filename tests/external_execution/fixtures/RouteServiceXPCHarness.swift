// SPDX-License-Identifier: MIT
// Only the anonymous listener receives these synthetic hellos.
@main private final class ReplyPeer: NSObject, NSXPCListenerDelegate, ExternalHelperXPC {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection channel: NSXPCConnection) -> Bool {
        channel.exportedInterface = NSXPCInterface(with: ExternalHelperXPC.self)
        channel.exportedObject = self
        channel.resume()
        return true
    }

    func request(_ data: Data, reply: @escaping @Sendable (Data) -> Void) {
        guard let message = try? JSONDecoder().decode(RouteRequest.self, from: data),
              message.action == .hello,
              let response = try? JSONEncoder().encode(RouteResponse(message.id)) else { reply(Data()); return }
        reply(response)
    }

    @MainActor static func main() async throws {
        let peer = ReplyPeer()
        let listener = NSXPCListener.anonymous()
        listener.delegate = peer
        listener.resume()
        defer { listener.invalidate(); withExtendedLifetime(peer) {} }
        for reject in [false, true] {
            let client = RouteServiceClient(session: UUID(), index: 0)
            try await client.testReply(listener.endpoint, reject: reject)
        }
    }
}

private extension RouteServiceClient {
    func testReply(_ endpoint: NSXPCListenerEndpoint, reject: Bool) async throws {
        let channel = NSXPCConnection(listenerEndpoint: endpoint)
        channel.remoteObjectInterface = NSXPCInterface(with: ExternalHelperXPC.self)
        if reject { channel.setCodeSigningRequirement("identifier \"invalid.example.unrelated\"") }
        connection = channel
        channel.resume()
        defer { close() }

        do {
            try await exchange(.init(.hello, session: session, sequence: 0, index: 0))
            precondition(!reject && !closed && sequence == 1)
        } catch RouteServiceError.identity where reject {
            precondition(closed && connection == nil && sequence == 0)
        }
        precondition(waiting == nil && timeout == nil)
    }
}
