import Testing
import Foundation
@testable import WiettyShared

@Suite struct RemoteEndpointsTests {
    private let endpoints = RemoteEndpoints(
        RemoteConnection(id: UUID(), name: "B", host: "192.168.1.20", port: 7434, token: "tok")
    )

    @Test func controlSocketURL() {
        #expect(endpoints.control?.absoluteString == "ws://192.168.1.20:7434/control?token=tok")
    }

    /// The control channel is the old control socket's path with the channel's version
    /// after the token, which is how the server tells a client of the channel from an
    /// old one.
    @Test func theControlChannelURLCarriesTheProtocolVersion() {
        #expect(ControlProtocol.version == 1)
        #expect(endpoints.controlChannel?.absoluteString
                == "ws://192.168.1.20:7434/control?token=tok&protocol=1")
    }

    @Test func helloURL() {
        #expect(endpoints.hello?.absoluteString == "http://192.168.1.20:7434/api/hello?token=tok")
    }

    @Test func theAttachURLCarriesVersionAndMode() {
        #expect(endpoints.attach(sessionId: "s1", resize: .repaint)?.absoluteString
                == "ws://192.168.1.20:7434/attach?session=s1&token=tok&protocol=2&resize=repaint")
        #expect(endpoints.attach(sessionId: "s1", resize: .reflow)?.absoluteString
                == "ws://192.168.1.20:7434/attach?session=s1&token=tok&protocol=2&resize=reflow")
    }

    @Test func workspacesURL() {
        #expect(endpoints.workspaces?.absoluteString
                == "http://192.168.1.20:7434/api/workspaces?token=tok")
    }

    @Test func actionURLsUseUppercaseWorkspaceUUIDs() {
        let id = UUID(uuidString: "1B4E28BA-2FA1-11D2-883F-0016D3CCA427")!
        #expect(endpoints.openTerminal(workspaceId: id)?.absoluteString
                == "http://192.168.1.20:7434/api/workspaces/1B4E28BA-2FA1-11D2-883F-0016D3CCA427/terminal?token=tok")
        #expect(endpoints.openClaude(workspaceId: id)?.absoluteString
                == "http://192.168.1.20:7434/api/workspaces/1B4E28BA-2FA1-11D2-883F-0016D3CCA427/claude?token=tok")
    }

    /// Keyed by the row's id, not its session id: a row that has never been opened
    /// carries an empty session id, and that row is exactly the one activation has to
    /// reach.
    @Test func activateURLIsKeyedByRowId() {
        let id = UUID(uuidString: "1B4E28BA-2FA1-11D2-883F-0016D3CCA427")!
        #expect(endpoints.activate(refId: id)?.absoluteString
                == "http://192.168.1.20:7434/api/terminals/1B4E28BA-2FA1-11D2-883F-0016D3CCA427/activate?token=tok")
    }

    @Test func sessionActionURLs() {
        #expect(endpoints.restart(sessionId: "s1")?.absoluteString
                == "http://192.168.1.20:7434/api/sessions/s1/restart?token=tok")
        #expect(endpoints.stop(sessionId: "s1")?.absoluteString
                == "http://192.168.1.20:7434/api/sessions/s1/stop?token=tok")
        #expect(endpoints.close(sessionId: "s1")?.absoluteString
                == "http://192.168.1.20:7434/api/sessions/s1/close?token=tok")
    }

    @Test func aHostWithSpacesYieldsNoURL() {
        let bad = RemoteEndpoints(RemoteConnection(id: UUID(), name: "B", host: "not a host",
                                                  port: 7434, token: "tok"))
        #expect(bad.control == nil)
        #expect(bad.controlChannel == nil)
        #expect(bad.hello == nil)
    }

    // MARK: - Session ids with a percent sign

    // Session ids used to be iTerm2 GUIDs and then, for a time, tmux pane ids like "%12".
    // Today they are `gt:` plus a UUID, but the pane id stays the value tested here because
    // it is the hardest one the encoding has had to carry: "%"
    // is the percent-encoding escape character: left raw in a query value, `%12` is parsed
    // by `URL(string:)` as an escaped `U+0012` control character rather than the literal
    // pane id, so the server ends up attaching to no pane at all. These tests pin the fix
    // for `attach`'s query value: the produced URL must carry the pane id doubly-encoded
    // (`%25` + the original digits) so that a single percent-decode on the server, which is
    // what Hummingbird's `URI.queryParameters` does, recovers the exact original string.
    // `stop`/`restart`/`close` need the opposite treatment; see the test below for why.

    @Test func paneIdWithDoubleDigitsSurvivesRoundTrip() {
        let url = endpoints.attach(sessionId: "%12", resize: .repaint)
        #expect(url?.absoluteString
                == "ws://192.168.1.20:7434/attach?session=%2512&token=tok&protocol=2&resize=repaint")
        #expect(decodedQueryValue(url, name: "session") == "%12")
    }

    @Test func paneIdWithSingleDigitSurvivesRoundTrip() {
        let url = endpoints.attach(sessionId: "%3", resize: .repaint)
        #expect(url?.absoluteString
                == "ws://192.168.1.20:7434/attach?session=%253&token=tok&protocol=2&resize=repaint")
        #expect(decodedQueryValue(url, name: "session") == "%3")
    }

    // `stop`/`restart`/`close` put sessionId in a *path* segment, not a query value, and the
    // server's router never percent-decodes path segments (only `URI.queryParameters`
    // does). So unlike `attach`, these must interpolate the pane id raw: encoding it
    // here with no decode step on the other end would turn `%12` into the literal
    // string `%2512` server-side, which matches no session. This test pins that the pane
    // id survives unencoded, not that it round-trips through a decode.
    @Test func paneIdInSessionActionURLsIsLeftRawForTheUndecodingPathRouter() {
        let restart = endpoints.restart(sessionId: "%12")
        #expect(restart?.absoluteString == "http://192.168.1.20:7434/api/sessions/%12/restart?token=tok")

        let stop = endpoints.stop(sessionId: "%12")
        #expect(stop?.absoluteString == "http://192.168.1.20:7434/api/sessions/%12/stop?token=tok")

        let close = endpoints.close(sessionId: "%12")
        #expect(close?.absoluteString == "http://192.168.1.20:7434/api/sessions/%12/close?token=tok")
    }

    @Test func tokenNeedingEncodingSurvivesRoundTrip() {
        let withSpecialToken = RemoteEndpoints(
            RemoteConnection(id: UUID(), name: "B", host: "192.168.1.20", port: 7434, token: "a&b=c t")
        )
        let url = withSpecialToken.control
        #expect(url?.absoluteString == "ws://192.168.1.20:7434/control?token=a%26b%3Dc%20t")
        #expect(decodedQueryValue(url, name: "token") == "a&b=c t")
    }

    @Test func tokenNeedingEncodingSurvivesRoundTripOnTheControlChannelAndHello() {
        let withSpecialToken = RemoteEndpoints(
            RemoteConnection(id: UUID(), name: "B", host: "192.168.1.20", port: 7434, token: "a&b=c t")
        )
        let channel = withSpecialToken.controlChannel
        #expect(channel?.absoluteString
                == "ws://192.168.1.20:7434/control?token=a%26b%3Dc%20t&protocol=1")
        #expect(decodedQueryValue(channel, name: "token") == "a&b=c t")
        #expect(decodedQueryValue(channel, name: "protocol") == "1")
        let hello = withSpecialToken.hello
        #expect(hello?.absoluteString == "http://192.168.1.20:7434/api/hello?token=a%26b%3Dc%20t")
        #expect(decodedQueryValue(hello, name: "token") == "a&b=c t")
    }

    /// Percent-decodes a single query value the way Hummingbird's `URI.value.percentDecode()`
    /// does server-side, so these tests exercise the whole round trip rather than only the
    /// client-side URL shape.
    private func decodedQueryValue(_ url: URL?, name: String) -> String? {
        guard let url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        return components.queryItems?.first { $0.name == name }?.value
    }
}
