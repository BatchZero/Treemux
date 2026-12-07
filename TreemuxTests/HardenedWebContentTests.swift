import XCTest
@testable import Treemux

final class HardenedWebContentTests: XCTestCase {
    func test_cspInjectedIntoHead() {
        let out = HardenedWebContent.cspWrapped("<html><head><title>x</title></head><body>hi</body></html>")
        XCTAssertTrue(out.contains("Content-Security-Policy"))
        XCTAssertTrue(out.contains("default-src 'none'"))
        XCTAssertTrue(out.contains("img-src data:"))
    }

    func test_cspInjectedWhenNoHead() {
        let out = HardenedWebContent.cspWrapped("<body>hi</body>")
        XCTAssertTrue(out.contains("Content-Security-Policy"))
        XCTAssertTrue(out.contains("hi"))
    }

    func test_ruleListBlocksAll() {
        XCTAssertTrue(HardenedWebContent.egressBlockRuleListJSON.contains("block"))
        XCTAssertTrue(HardenedWebContent.egressBlockRuleListJSON.contains(".*"))
    }

    func test_cspInjectedIntoHeadWithAttributes() {
        let input = #"<html><head data-x="y"><title>t</title></head><body>hi</body></html>"#
        let out = HardenedWebContent.cspWrapped(input)
        XCTAssertTrue(out.contains("Content-Security-Policy"), "CSP must be injected")
        if let headRange = out.range(of: #"<head[^>]*>"#, options: [.regularExpression, .caseInsensitive]),
           let cspRange = out.range(of: "Content-Security-Policy") {
            XCTAssertTrue(cspRange.lowerBound >= headRange.upperBound,
                          "CSP must appear after the <head> opening tag")
        } else {
            XCTFail("Could not find head tag or CSP in output")
        }
    }

    func test_cspInjectedIntoHeadUppercase() {
        let input = "<HTML><HEAD><title>t</title></HEAD><BODY>hi</BODY></HTML>"
        let out = HardenedWebContent.cspWrapped(input)
        XCTAssertTrue(out.contains("Content-Security-Policy"))
        XCTAssertTrue(out.contains("default-src 'none'"))
    }

    func test_cspInjectedIntoHeadWithTrailingSpace() {
        let input = "<html><head ><title>t</title></head><body>hi</body></html>"
        let out = HardenedWebContent.cspWrapped(input)
        XCTAssertTrue(out.contains("Content-Security-Policy"))
        XCTAssertTrue(out.contains("default-src 'none'"))
    }

    // MARK: - Workspace sandbox helpers

    func test_workspaceURLRoundTripsInsideRoot() {
        let url = HardenedWebContent.workspaceURL(
            forPath: "/repo/docs/demo/index.html",
            workspaceRoot: "/repo"
        )
        XCTAssertEqual(url?.absoluteString, "treemux-preview://workspace/docs/demo/index.html")
        let resolved = url.flatMap {
            HardenedWebContent.resolvedWorkspacePath(for: $0, workspaceRoot: "/repo")
        }
        XCTAssertEqual(resolved, "/repo/docs/demo/index.html")
    }

    func test_workspaceURLRejectsFileOutsideRoot() {
        XCTAssertNil(
            HardenedWebContent.workspaceURL(forPath: "/etc/passwd", workspaceRoot: "/repo")
        )
        XCTAssertNil(
            HardenedWebContent.workspaceURL(forPath: "/repo2/index.html", workspaceRoot: "/repo")
        )
    }

    func test_resolvedWorkspacePathBlocksTraversal() {
        let escape = URL(string: "treemux-preview://workspace/docs/../../etc/passwd")!
        XCTAssertNil(HardenedWebContent.resolvedWorkspacePath(for: escape, workspaceRoot: "/repo"))

        let wrongScheme = URL(string: "https://workspace/index.html")!
        XCTAssertNil(HardenedWebContent.resolvedWorkspacePath(for: wrongScheme, workspaceRoot: "/repo"))
    }

    func test_resolveRelativeWorkspacePath() {
        let resolved = HardenedWebContent.resolveRelativeWorkspacePath(
            "./images/arch.png?v=1#top",
            relativeTo: "/repo/docs/README.md",
            workspaceRoot: "/repo"
        )
        XCTAssertEqual(resolved, "/repo/docs/images/arch.png")

        let escaped = HardenedWebContent.resolveRelativeWorkspacePath(
            "../../etc/passwd",
            relativeTo: "/repo/docs/README.md",
            workspaceRoot: "/repo"
        )
        XCTAssertNil(escaped)
    }

    func test_workspaceCspAllowsSelfAndBlocksExternal() {
        let out = HardenedWebContent.workspaceCspWrapped("<!doctype html><html><head></head><body>Hi</body></html>")
        XCTAssertTrue(out.contains("treemux-preview:"))
        XCTAssertTrue(out.contains("script-src 'self'"))
        XCTAssertTrue(out.contains("data-treemux-base"))
        XCTAssertTrue(HardenedWebContent.workspaceEgressBlockRuleListJSON.contains("^https://.*"))
        XCTAssertFalse(HardenedWebContent.workspaceEgressBlockRuleListJSON.contains("|"),
                       "WebKit content blocker regex does not support disjunctions")
    }

    func test_workspaceURLRoundTripsUnicodeCJKPaths() {
        let root = "/home/lingfeng/code/julia仿真加速方案"
        let file = "/home/lingfeng/code/julia仿真加速方案/MTK与OpenModelica速度对比_1104/report/index.html"
        let url = HardenedWebContent.workspaceURL(forPath: file, workspaceRoot: root)
        XCTAssertNotNil(url)
        let resolved = url.flatMap { HardenedWebContent.resolvedWorkspacePath(for: $0, workspaceRoot: root) }
        XCTAssertEqual(resolved, HardenedWebContent.normalizedPath(file))
    }

    func test_mimeTypes() {
        XCTAssertEqual(HardenedWebContent.mimeType(forPath: "app.js"), "application/javascript; charset=utf-8")
        XCTAssertEqual(HardenedWebContent.mimeType(forPath: "style.css"), "text/css; charset=utf-8")
        XCTAssertEqual(HardenedWebContent.mimeType(forPath: "logo.svg"), "image/svg+xml")
        XCTAssertEqual(HardenedWebContent.mimeType(forPath: "font.woff2"), "font/woff2")
    }
}
