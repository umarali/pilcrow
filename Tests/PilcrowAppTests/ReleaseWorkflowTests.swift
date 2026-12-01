import Foundation
import XCTest

/// Guards the safety rules of the tagged release workflow (#1). Only a real tagged run on GitHub
/// shows that signing and notarization work. These tests read the workflow file as text, and run
/// the shell of the secrets check and the draft step against fakes, never against GitHub.
final class ReleaseWorkflowTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let secrets = [
        "DEVELOPER_ID_P12", "DEVELOPER_ID_P12_PASSWORD", "NOTARY_API_KEY", "NOTARY_API_KEY_ID", "NOTARY_API_ISSUER_ID",
    ]
    private static let built = "1111111111111111111111111111111111111111"
    private static let other = "2222222222222222222222222222222222222222"

    private func read(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    private func workflow() throws -> String {
        try read(".github/workflows/release.yml")
    }

    /// Each step's text, in order, from its `- ` line to the next step.
    private func steps() throws -> [String] {
        Array(try workflow().components(separatedBy: "\n      - ").dropFirst())
    }

    private func step(containing needle: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let matches = try steps().filter { $0.contains(needle) }
        XCTAssertEqual(matches.count, 1, "One step should contain \(needle)", file: file, line: line)
        return try XCTUnwrap(matches.first, file: file, line: line)
    }

    /// The step's `run: |` block as the runner gets it, with the YAML indentation removed.
    private func script(of step: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let lines = step.components(separatedBy: "\n")
        let start = try XCTUnwrap(lines.firstIndex { $0 == "        run: |" }, "step should have a run block", file: file, line: line)
        var body: [String] = []
        for line in lines[(start + 1)...] {
            if line.isEmpty { body.append(""); continue }
            guard line.hasPrefix("          ") else { break }
            body.append(String(line.dropFirst(10)))
        }
        return body.joined(separator: "\n") + "\n"
    }

    /// The step's `env:` entries.
    private func environment(of step: String) -> [String] {
        let lines = step.components(separatedBy: "\n")
        guard let start = lines.firstIndex(of: "        env:") else { return [] }
        return Array(lines[(start + 1)...].prefix { $0.hasPrefix("          ") }.map { $0.trimmingCharacters(in: .whitespaces) })
    }

    /// Runs a step's script the way the runner does (`bash -e`), in a scratch folder whose `bin`
    /// comes first on PATH. Returns the exit status and the combined output.
    private func run(_ script: String, environment: [String: String], in folder: URL) throws -> (status: Int32, output: String) {
        let file = folder.appendingPathComponent("step.sh")
        try script.write(to: file, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-e", file.path]
        process.currentDirectoryURL = folder
        process.environment = environment.merging(["PATH": folder.appendingPathComponent("bin").path + ":/usr/bin:/bin"]) { $1 }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pilcrow-release-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("bin"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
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

    func testFirstStepSeesOnlyWhetherEachSecretIsSet() throws {
        let text = try workflow()
        XCTAssertEqual(secretNames(in: text), Set(Self.secrets), "docs/building.md and these tests list the release secrets")
        let first = try XCTUnwrap(try steps().first)
        XCTAssertLessThan(try offset(of: "Check release secrets", in: text), try offset(of: "uses: actions/checkout@", in: text))
        XCTAssertEqual(environment(of: first), Self.secrets.map { "HAS_\($0): ${{ secrets.\($0) != '' }}" },
                       "The first step gets a true/false indicator per secret, never a value")
        let building = try read("docs/building.md")
        for name in Self.secrets {
            XCTAssertTrue(building.contains("`\(name)`"), "docs/building.md should describe \(name)")
        }

        let folder = try scratchFolder()
        let check = try script(of: first)
        let all = Dictionary(uniqueKeysWithValues: Self.secrets.map { ("HAS_\($0)", "true") })
        XCTAssertEqual(try run(check, environment: all, in: folder).status, 0)
        for name in Self.secrets {
            for absent in [["HAS_\(name)": "false"], [:]] {
                var environment = all.filter { $0.key != "HAS_\(name)" }
                environment.merge(absent) { $1 }
                let result = try run(check, environment: environment, in: folder)
                XCTAssertNotEqual(result.status, 0, "A missing \(name) should stop the run")
                XCTAssertTrue(result.output.contains("Missing release secrets: \(name)."), result.output)
            }
        }
        let none = try run(check, environment: [:], in: folder)
        XCTAssertNotEqual(none.status, 0)
        XCTAssertTrue(none.output.contains("Missing release secrets: \(Self.secrets.joined(separator: " "))."), none.output)
    }

    func testEachSecretValueReachesOnlyTheStepThatUsesIt() throws {
        let text = try workflow()
        XCTAssertFalse(text.components(separatedBy: "\n").contains { $0 == "env:" || $0 == "    env:" },
                       "No workflow- or job-level env, which every step would inherit")
        let all = try steps()
        let owners: [String: String] = [
            "DEVELOPER_ID_P12": "security import", "DEVELOPER_ID_P12_PASSWORD": "security import",
            "NOTARY_API_KEY": "xcrun notarytool submit", "NOTARY_API_KEY_ID": "xcrun notarytool submit",
            "NOTARY_API_ISSUER_ID": "xcrun notarytool submit",
        ]
        let tests = try XCTUnwrap(all.firstIndex { $0.contains("./tools/test.sh") })
        for name in Self.secrets {
            let readers = all.indices.filter { all[$0].contains("${{ secrets.\(name) }}") }
            let command = try XCTUnwrap(owners[name])
            let owner = try XCTUnwrap(all.firstIndex { $0.contains(command) })
            XCTAssertEqual(readers, [owner], "\(name) should be in the environment of only the step that uses it")
            XCTAssertGreaterThan(owner, tests, "\(name) should reach a step only after the tests")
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
            "codesign --verify --deep --strict", "shasum -a 256", "git/ref/tags/", "gh release create",
        ].map { try offset(of: $0, in: text) }
        XCTAssertEqual(order, order.sorted())
    }

    func testReleasesOnlyTheCommitItCheckedOutAndOnlyFromMain() throws {
        let text = try workflow()
        XCTAssertTrue(text.contains("fetch-depth: 0"), "The main check needs origin/main")
        let version = try step(containing: "id: version")
        XCTAssertTrue(version.contains(#"echo "commit=$(git rev-parse HEAD)" >> "$GITHUB_OUTPUT""#))
        let main = try step(containing: "git merge-base --is-ancestor")
        XCTAssertEqual(environment(of: main), ["BUILT_COMMIT: ${{ steps.version.outputs.commit }}"])
        XCTAssertTrue(main.contains(#"git merge-base --is-ancestor "$BUILT_COMMIT" origin/main"#))
    }

    // MARK: The draft release

    /// A fake `gh` that answers `gh api <path> --jq <filter>` from `api/<path with / as _>` through
    /// the system jq, as gh's `--jq` does, and records the arguments of `gh release create`.
    private func installFakeGH(in folder: URL, objects: [String: String]) throws {
        let api = folder.appendingPathComponent("api")
        try FileManager.default.createDirectory(at: api, withIntermediateDirectories: true)
        for (path, json) in objects {
            try json.write(to: api.appendingPathComponent(path.replacingOccurrences(of: "/", with: "_")), atomically: true, encoding: .utf8)
        }
        let gh = folder.appendingPathComponent("bin/gh")
        try """
        #!/bin/sh
        here="$(cd "$(dirname "$0")/.." && pwd)"
        if [ "$1" = api ] && [ "$3" = --jq ] && [ "$#" -eq 4 ]; then
          answer="$here/api/$(printf '%s' "$2" | tr '/' '_')"
          [ -f "$answer" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
          exec /usr/bin/jq -r "$4" "$answer"
        fi
        if [ "$1" = release ] && [ "$2" = create ]; then
          shift 2
          printf '%s\\n' "$@" > "$here/created"
          exit 0
        fi
        echo "fake gh: unexpected arguments: $*" >&2
        exit 2

        """.write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
    }

    private func ref(_ type: String, _ sha: String) -> String {
        #"{"ref":"refs/tags/v0.1.0","object":{"type":"\#(type)","sha":"\#(sha)"}}"#
    }

    private func tag(_ type: String, _ sha: String) -> String {
        #"{"tag":"v0.1.0","object":{"type":"\#(type)","sha":"\#(sha)"}}"#
    }

    /// Runs the draft step against the fake. Returns the result and `gh release create`'s arguments, if it ran.
    private func createDraft(objects: [String: String], built: String = built) throws -> (status: Int32, output: String, created: [String]?) {
        let folder = try scratchFolder()
        try installFakeGH(in: folder, objects: objects)
        let draft = try script(of: try step(containing: "gh release create"))
        let result = try run(draft, environment: [
            "GH_TOKEN": "fake-token", "GH_REPO": "owner/pilcrow", "GITHUB_REF_NAME": "v0.1.0", "VERSION": "0.1.0",
            "BUILT_COMMIT": built,
        ], in: folder)
        let created = try? String(contentsOf: folder.appendingPathComponent("created"), encoding: .utf8)
        return (result.status, result.output, created.map { Array($0.components(separatedBy: "\n").dropLast()) })
    }

    func testDraftStepComesLastAndReadsTheBuiltCommit() throws {
        let all = try steps()
        XCTAssertEqual(all.firstIndex { $0.contains("gh release create") }, all.count - 2, "Only the cleanup runs after the draft")
        let draft = try step(containing: "gh release create")
        XCTAssertTrue(environment(of: draft).contains("BUILT_COMMIT: ${{ steps.version.outputs.commit }}"))
        XCTAssertTrue(environment(of: draft).contains("GH_TOKEN: ${{ github.token }}"))
    }

    func testDraftIsCreatedWhenTheTagStillPointsAtTheBuiltCommit() throws {
        let lightweight = try createDraft(objects: ["repos/owner/pilcrow/git/ref/tags/v0.1.0": ref("commit", Self.built)])
        XCTAssertEqual(lightweight.status, 0, lightweight.output)
        let arguments = try XCTUnwrap(lightweight.created, "gh release create should run")
        XCTAssertEqual(Array(arguments.prefix(3)), ["v0.1.0", "dist/Pilcrow-0.1.0.zip", "dist/Pilcrow-0.1.0.zip.sha256"])
        for flag in ["--draft", "--verify-tag", "--generate-notes"] {
            XCTAssertTrue(arguments.contains(flag), "gh release create should get \(flag)")
        }
        let notes = try XCTUnwrap(arguments.firstIndex(of: "--notes")).advanced(by: 1)
        XCTAssertTrue(arguments[notes].contains("Built from commit \(Self.built)."), "The publisher sees the built commit")

        let annotated = try createDraft(objects: [
            "repos/owner/pilcrow/git/ref/tags/v0.1.0": ref("tag", "aaaa"),
            "repos/owner/pilcrow/git/tags/aaaa": tag("commit", Self.built),
        ])
        XCTAssertEqual(annotated.status, 0, annotated.output)
        XCTAssertNotNil(annotated.created, "An annotated tag is peeled to its commit")
    }

    func testNoDraftUnlessTheTagProvablyPointsAtTheBuiltCommit() throws {
        let cases: [(String, [String: String], String)] = [
            ("moved tag", ["repos/owner/pilcrow/git/ref/tags/v0.1.0": ref("commit", Self.other)], Self.built),
            ("recreated annotated tag", [
                "repos/owner/pilcrow/git/ref/tags/v0.1.0": ref("tag", "aaaa"),
                "repos/owner/pilcrow/git/tags/aaaa": tag("commit", Self.other),
            ], Self.built),
            ("deleted tag", [:], Self.built),
            ("unreadable annotated tag", ["repos/owner/pilcrow/git/ref/tags/v0.1.0": ref("tag", "aaaa")], Self.built),
            ("tag of a tree", ["repos/owner/pilcrow/git/ref/tags/v0.1.0": ref("tree", Self.built)], Self.built),
            ("endless tag chain", [
                "repos/owner/pilcrow/git/ref/tags/v0.1.0": ref("tag", "aaaa"),
                "repos/owner/pilcrow/git/tags/aaaa": tag("tag", "aaaa"),
            ], Self.built),
            ("unexpected reply", ["repos/owner/pilcrow/git/ref/tags/v0.1.0": #"[{"ref":"refs/tags/v0.1.0"}]"#], Self.built),
            ("no built commit and no tag", [:], ""),
        ]
        for (name, objects, built) in cases {
            let result = try createDraft(objects: objects, built: built)
            XCTAssertNotEqual(result.status, 0, "\(name): the step should fail")
            XCTAssertNil(result.created, "\(name): no release should be created")
            XCTAssertTrue(result.output.contains("::error::Tag v0.1.0 points at"), "\(name): \(result.output)")
        }
        let moved = try createDraft(objects: ["repos/owner/pilcrow/git/ref/tags/v0.1.0": ref("commit", Self.other)])
        XCTAssertTrue(moved.output.contains(Self.other) && moved.output.contains(Self.built), "Name both commits: \(moved.output)")
    }

    // MARK: The release checks

    /// The lines under `heading`, up to the next heading of the same or a higher level.
    private func section(_ heading: String, of path: String) throws -> String {
        let lines = try read(path).components(separatedBy: "\n")
        let start = try XCTUnwrap(lines.firstIndex(of: heading), "\(path) should have \(heading)")
        let level = heading.prefix { $0 == "#" }.count
        let rest = lines[(start + 1)...].prefix { line in
            let hashes = line.prefix { $0 == "#" }.count
            return !(hashes > 0 && hashes <= level && line.dropFirst(hashes).hasPrefix(" "))
        }
        return rest.joined(separator: "\n")
    }

    /// Release-tag protection stays on throughout. Checks that move, delete or leave behind a
    /// `v*` tag run in a disposable repository, and nothing asks to disable a ruleset or to
    /// delete or move a tag in the real one.
    func testReleaseChecksKeepTagProtectionOn() throws {
        let checks = [
            ("docs/manual-testing.md", try section("## Release", of: "docs/manual-testing.md")),
            ("docs/building.md", try section("## Release", of: "docs/building.md")),
        ]
        for (path, text) in checks {
            for forbidden in ["**Disabled**", "git push origin :", "git push --force origin", "git push -f origin"] {
                XCTAssertFalse(text.contains(forbidden), "\(path) should not ask for \(forbidden) on the real repository")
            }
        }
        let manual = checks[0].1
        XCTAssertTrue(manual.contains("disposable repository"), "Destructive ruleset checks need a disposable repository")
        XCTAssertTrue(manual.contains("gh repo delete"), "The disposable repository is deleted afterwards")
    }

    /// The tags the release checks push stop at the version check, on every run and re-run.
    func testVersionCheckRefusesTheChecklistTags() throws {
        let check = try script(of: try step(containing: "id: version"))
        let folder = try scratchFolder()
        let core = folder.appendingPathComponent("Sources/PilcrowCore")
        try FileManager.default.createDirectory(at: core, withIntermediateDirectories: true)
        try "public enum PilcrowCore {\n    public static let version = \"0.1.0\"\n}\n"
            .write(to: core.appendingPathComponent("PilcrowCore.swift"), atomically: true, encoding: .utf8)
        let git = folder.appendingPathComponent("bin/git")
        try "#!/bin/sh\necho \(Self.built)\n".write(to: git, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: git.path)
        let manual = try section("## Release", of: "docs/manual-testing.md")
        for tag in ["v0.0.0-ruleset-check", "v0.0.0-version-check"] {
            XCTAssertTrue(manual.contains(tag), "docs/manual-testing.md should use \(tag)")
            let output = folder.appendingPathComponent("output")
            try Data().write(to: output)
            let result = try run(check, environment: ["GITHUB_REF_NAME": tag, "GITHUB_OUTPUT": output.path], in: folder)
            XCTAssertNotEqual(result.status, 0, "\(tag) should stop at the version check")
            XCTAssertTrue(result.output.contains("::error::Tag \(tag) does not match PilcrowCore.version (0.1.0)"), result.output)
            XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "", "\(tag) should record no version or commit")
        }
        let output = folder.appendingPathComponent("output")
        try Data().write(to: output)
        let release = try run(check, environment: ["GITHUB_REF_NAME": "v0.1.0", "GITHUB_OUTPUT": output.path], in: folder)
        XCTAssertEqual(release.status, 0, release.output)
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "version=0.1.0\ncommit=\(Self.built)\n")
    }

    func testActionsArePinnedToFullCommits() throws {
        let release = actions(in: try workflow())
        XCTAssertFalse(release.isEmpty)
        let pinned = try NSRegularExpression(pattern: #"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+$"#)
        for action in release {
            let range = NSRange(action.startIndex..., in: action)
            XCTAssertNotNil(pinned.firstMatch(in: action, range: range),
                            "Pin \(action) to a reviewed 40-hex commit with its version as a comment")
        }
    }
}
