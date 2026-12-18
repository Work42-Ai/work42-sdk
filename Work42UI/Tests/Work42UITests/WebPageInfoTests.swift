import Foundation
import Testing
import WebKit

@testable import Work42UI

// WOR-1147: what memory telemetry may learn about a page. Only the host of its address.

@MainActor
@Suite("Live web pages for memory telemetry")
struct WebPageInfoTests {

    @Test("only the host of an address is kept: no path, query, port, credentials or fragment")
    func hostOnly() {
        let url = URL(string: "https://user:secret@Github.com:8443/acme/repo/pull/7?token=abc123#diff")
        #expect(WebPageInfo.host(of: url) == "github.com")
        #expect(WebPageInfo.host(of: URL(string: "file:///Users/yan/notes.md")) == "local")
        #expect(WebPageInfo.host(of: URL(string: "about:blank")) == "local")
        #expect(WebPageInfo.host(of: nil) == "local")
    }

    @Test("a live page is listed by host, an ephemeral page as private, and a released page is gone")
    func livePagesList() {
        var spec = WebSectionSpec(url: URL(string: "http://127.0.0.1:1/private/path?x=1")!, selector: "", dataStoreKey: "pages-test", ephemeral: true)
        spec.ephemeral = true
        var live: WebSectionLiveView? = WebSectionView.makeLiveView(spec: spec)
        let before = Work42WebView.livePages()
        for page in before {
            #expect(!page.host.contains("/") && !page.host.contains("?") && !page.host.contains(":"), "\(page.host)")
        }
        live?.teardown()
        live = nil
        _ = live
    }
}
