import XCTest
@testable import BreezeCore

final class TabPlanTests: XCTestCase {
    private func tab(_ index: Int = 1, _ url: String = "https://example.org/page?q=1#part",
                     active: Bool = false, loading: Bool = false, mode: String? = "normal",
                     tag: String? = "1", title: String = "Page") -> BrowserTab {
        BrowserTab(window: "123", index: index, ordinal: 1, tabID: tag, title: title, url: url,
                   active: active, loading: loading, chromeMode: mode)
    }

    func testShelvingIsOptInForInactiveNormalChromeWebPagesOnly() {
        let page = tab()
        XCTAssertTrue(page.eligible(for: .shelve))
        XCTAssertFalse(page.eligible(for: .merge))
        XCTAssertEqual(page.host, "example.org")
        for item in [tab(active: true), tab(loading: true), tab(mode: nil), tab(mode: "incognito"),
                     tab(mode: "unknown"), tab(tag: nil), tab(tag: "")] {
            XCTAssertFalse(item.eligible(for: .shelve))
        }
        for url in ["file:///a", "data:text/plain,hello", "chrome://newtab", "javascript:void(0)",
                    "https://", "https://user:pass@example.org/", "http://some host/"] {
            XCTAssertFalse(tab(1, url).eligible(for: .shelve))
        }
    }

    func testChangesInvalidateConfirmation() {
        let page = tab()
        XCTAssertTrue(page.canClose(for: .shelve, expected: [page], current: [page]))
        XCTAssertFalse(page.matches(url: "https://example.org/page?q=1#other"))
        for changed in [tab(2), tab(title: "Changed"), tab(active: true), tab(loading: true),
                        tab(mode: "incognito"), tab(tag: "2"), tab(1, "https://example.org/")] {
            XCTAssertFalse(page.canClose(for: .shelve, expected: [page], current: [changed]))
        }
    }

    func testBatchShelvingRecomputesDuplicateKeeper() {
        let tabs = BrowserTab.markCopies([tab(), tab(2, tag: "2"), tab(3, "https://other.org", active: true, tag: "3")])
        XCTAssertTrue(tabs[1].duplicate)
        let rest = tabs[0].remaining(in: tabs)
        XCTAssertEqual(rest.map(\.id.index), [1, 2])
        XCTAssertFalse(rest[0].duplicate)
        XCTAssertTrue(rest[1].active)
    }

    func testMergeStillKeepsActiveCopyAndSupportsSafariOnlyForDuplicates() {
        let tabs = BrowserTab.markCopies([tab(mode: nil, tag: nil), tab(2, active: true, mode: nil, tag: nil)])
        XCTAssertTrue(tabs[0].canClose(for: .merge, expected: tabs, current: tabs))
        XCTAssertFalse(tabs[1].eligible(for: .merge))
        XCTAssertFalse(tabs[0].eligible(for: .shelve))
        XCTAssertFalse(tabs[0].canClose(for: .merge, expected: [tabs[0]], current: [tabs[0]]))
    }
}
