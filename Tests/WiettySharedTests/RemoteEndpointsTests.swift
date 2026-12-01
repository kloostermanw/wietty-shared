import Testing
import Foundation
@testable import WiettyShared

@Suite struct RemoteEndpointsTests {
    private let endpoints = RemoteEndpoints(
        RemoteConnection(id: UUID(), name: "B", host: "192.168.1.20", port: 7434, token: "tok")
    )

    /// The control channel's version goes after the token. A server of the channel
    /// closes a socket that names none.
    @Test func theControlChannelURLCarriesTheProtocolVersion() {
        #expect(ControlProtocol.version == 1)
        #expect(endpoints.control?.absoluteString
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

    @Test func aHostWithSpacesYieldsNoURL() {
        let bad = RemoteEndpoints(RemoteConnection(id: UUID(), name: "B", host: "not a host",
                                                  port: 7434, token: "tok"))
        #expect(bad.control == nil)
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

    @Test func tokenNeedingEncodingSurvivesRoundTripOnTheControlChannelAndHello() {
        let withSpecialToken = RemoteEndpoints(
            RemoteConnection(id: UUID(), name: "B", host: "192.168.1.20", port: 7434, token: "a&b=c t")
        )
        let channel = withSpecialToken.control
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
