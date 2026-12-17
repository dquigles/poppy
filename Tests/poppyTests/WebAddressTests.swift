import Foundation
import Testing
@testable import poppy

/// Web sessions' address field and `poppy-web` command (DESIGN §9.18).
struct WebAddressTests {
    @Test func typedURLs() {
        #expect(WebAddress.url(fromTyped: "claude.ai")?.absoluteString == "https://claude.ai")
        #expect(WebAddress.url(fromTyped: "  https://example.com/a?b=1 ")?.absoluteString == "https://example.com/a?b=1")
        #expect(WebAddress.url(fromTyped: "http://example.com")?.absoluteString == "http://example.com")
        #expect(WebAddress.url(fromTyped: "localhost:3000")?.absoluteString == "http://localhost:3000")
        #expect(WebAddress.url(fromTyped: "127.0.0.1:8080/x")?.absoluteString == "http://127.0.0.1:8080/x")
    }

    @Test func typedTextSearches() {
        #expect(WebAddress.url(fromTyped: "swift testing")?.absoluteString == WebAddress.searchURL + "swift%20testing")
        #expect(WebAddress.url(fromTyped: "a&b")?.absoluteString == WebAddress.searchURL + "a%26b")
        #expect(WebAddress.url(fromTyped: "   ") == nil)
    }

    @Test func commandRoundTrip() {
        let url = URL(string: "https://claude.ai/new")!
        let command = WebAddress.command(for: url)
        #expect(command == "poppy-web https://claude.ai/new")
        #expect(WebAddress.url(fromCommand: command) == url)
        #expect(WebAddress.command(for: nil) == "poppy-web")
        #expect(WebAddress.command(for: URL(string: "about:blank")) == "poppy-web")
        #expect(WebAddress.url(fromCommand: "poppy-web") == nil)
        #expect(WebAddress.url(fromCommand: "claude https://x.com") == nil)
    }

    @Test func harness() {
        #expect(Harness(command: "poppy-web https://claude.ai") == .web)
        #expect(Harness(command: "poppy-web") == .web)
        #expect(Harness(command: "poppy-web").displayName == "Web")
    }

    @Test func siteName() {
        #expect(WebAddress.siteName(URL(string: "https://www.github.com/x")) == "github.com")
        #expect(WebAddress.siteName(URL(string: "https://claude.ai")) == "claude.ai")
        #expect(WebAddress.siteName(nil) == "Web")
    }
}
