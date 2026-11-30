import Foundation
import XCTest

/// Guards the safety rules of the tagged release workflow (#1). Only a real tagged run on GitHub
/// shows that signing and notarization work; these tests read the workflow file as text.
final class ReleaseWorkflowTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func read(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    private func workflow() throws -> String {
        try read(".github/workflows/release.yml")
    }

    /// The lines of a top-level key, from its own line up to the next top-level key.
    private func topLevelBlock(_ key: String, in text: String) -> [String] {
        var block: [String] = []
        for line in text.components(separatedBy: "\n") {
            let topLevel = !line.isEmpty && !line.hasPrefix(" ") && !line.hasPrefix("#")
            if topLevel && !block.isEmpty { break }
            if topLevel && line.hasPrefix("\(key):") { block.append(line); continue }
            if !block.isEmpty && !line.trimmingCharacters(in: .whitespaces).isEmpty { block.append(line) }
        }
        return block
    }

    private func secretNames(in text: String) -> Set<String> {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")
        return Set(text.components(separatedBy: "secrets.").dropFirst().map { String($0.prefix { allowed.contains($0) }) })
    }

    private func actions(in text: String) -> [String] {
        text.components(separatedBy: "\n").compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let body = trimmed.hasPrefix("- ") ? String(trimmed.dropFirst(2)) : trimmed
            return body.hasPrefix("uses: ") ? String(body.dropFirst(6)) : nil
        }
    }

    private func offset(of needle: String, in text: String, file: StaticString = #filePath, line: UInt = #line) throws -> Int {
        let range = try XCTUnwrap(text.range(of: needle), "release.yml should contain \(needle)", file: file, line: line)
        return text.distance(from: text.startIndex, to: range.lowerBound)
    }

    func testRunsOnlyForPushedVersionTags() throws {
        let text = try workflow()
        XCTAssertEqual(topLevelBlock("on", in: text), ["on:", "  push:", "    tags: [\"v*\"]"])
        XCTAssertFalse(text.contains("pull_request"), "Never run release signing for pull requests")
    }

    func testOnlyTheReleaseJobCanWrite() throws {
        let text = try workflow()
        XCTAssertEqual(topLevelBlock("permissions", in: text), ["permissions: {}"])
        let jobs = topLevelBlock("jobs", in: text).filter { $0.hasPrefix("  ") && !$0.hasPrefix("   ") }
        XCTAssertEqual(jobs, ["  release:"])
        let writes = text.components(separatedBy: "\n").filter { $0.hasSuffix(": write") }
        XCTAssertEqual(writes, ["      contents: write"])
        XCTAssertTrue(text.contains("    permissions:\n      contents: write\n"))
    }

    func testSecretsAreCheckedBeforeCheckoutAndDocumented() throws {
        let text = try workflow()
        let names = secretNames(in: text)
        XCTAssertFalse(names.isEmpty)
        let head = String(text.prefix(try offset(of: "uses: actions/checkout@", in: text)))
        let checked = try XCTUnwrap(head.components(separatedBy: "\n").first { $0.contains("for name in ") })
        let building = try read("docs/building.md")
        for name in names.sorted() {
            XCTAssertTrue(head.contains("\(name): ${{ secrets.\(name) }}"), "\(name) should reach the first step")
            XCTAssertTrue(checked.contains(" \(name)"), "\(name) should be checked before anything else runs")
            XCTAssertTrue(building.contains("`\(name)`"), "docs/building.md should describe \(name)")
        }
    }

    func testTemporaryKeychainIsAlwaysDeletedLast() throws {
        let steps = try workflow().components(separatedBy: "\n      - ")
        let cleanup = try XCTUnwrap(steps.last)
        XCTAssertTrue(cleanup.contains("if: always()"))
        XCTAssertTrue(cleanup.contains("security delete-keychain"))
        let lines = cleanup.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let delete = try XCTUnwrap(lines.firstIndex { $0.contains("security delete-keychain") })
        XCTAssertTrue(lines[delete].contains("||"), "A failed delete must not stop the step before the files go")
        let removeFiles = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("rm -f") })
        XCTAssertGreaterThan(removeFiles, delete)
        XCTAssertEqual(steps.filter { $0.contains("security create-keychain") }.count, 1)
    }

    func testPublishesOnlyAfterTestsNotarizationAndVerification() throws {
        let text = try workflow()
        let order = try [
            "GITHUB_REF_NAME", "git merge-base --is-ancestor", "./tools/test.sh", "security import", "./tools/build-app.sh",
            "lipo -archs",
            "xcrun notarytool submit", "xcrun stapler staple", "spctl -a -vv",
            "codesign --verify --deep --strict", "shasum -a 256", "gh release create",
        ].map { try offset(of: $0, in: text) }
        XCTAssertEqual(order, order.sorted())
    }

    func testReleaseStaysADraftUntilTheOwnerPublishesIt() throws {
        let create = try XCTUnwrap(try workflow().components(separatedBy: "\n      - ")
            .first { $0.contains("gh release create") })
        XCTAssertTrue(create.contains("--draft"), "The owner checks the download before publishing")
        XCTAssertTrue(create.contains("--verify-tag"), "Never let gh recreate a deleted tag on another commit")
    }

    func testReleasesOnlyCommitsOnMain() throws {
        let text = try workflow()
        XCTAssertTrue(text.contains("fetch-depth: 0"), "The main check needs origin/main")
        XCTAssertTrue(text.contains(#"git merge-base --is-ancestor "$GITHUB_SHA" origin/main"#))
    }

    func testActionsArePinnedLikeCI() throws {
        let release = actions(in: try workflow())
        XCTAssertFalse(release.isEmpty)
        XCTAssertTrue(Set(release).isSubset(of: Set(actions(in: try read(".github/workflows/ci.yml")))),
                      "Use the same action references as ci.yml: \(release)")
    }
}
