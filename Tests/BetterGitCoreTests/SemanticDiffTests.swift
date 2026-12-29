import Foundation
import Testing

@testable import BetterGitCore

@Suite struct SemanticDiffTests {
    @Test func resolvesPinnedCallersAndLocalesWithoutCheckingOut() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let api = "src/client.ts"
        let call = "src/use client.tsx"
        let en = "locales/en.json"
        try f.put(api, "export function run(id: string) { return id }")
        try f.put(call, "import { run as execute } from './client'\nexecute('test')")
        try f.put(en, #"{"button":"Run"}"#)
        try f.put("locales/fr.json", #"{"button":"Lancer"}"#)
        try f.commit("First")
        try f.put(api, "export function run(id: number) { return id }")
        try f.put(en, #"{"button":"Run","retry":"Retry"}"#)
        try f.commit("Change public interface")
        let set = try await committed(f)
        try f.put("locales/fr.json", #"{"button":"Lancer","retry":"Reessayer"}"#)
        try f.put(call, "export const unused = 1")
        let dirty = try f.git("status", "--porcelain")
        let report = try #require(try await analyze(api, set))
        #expect(report.items.first?.related == [SemanticLocation(call, .right, 2)])
        let copy = try #require(try await analyze(en, set))
        #expect(copy.items.first?.action == .missing && copy.items.first?.detail.contains("fr") == true)
        let again = try await analyze(api, set)
        #expect(again == report)
        #expect(try f.git("status", "--porcelain") == dirty)
    }

    @Test func workingChangesNeverReuseOldTextOrRelatedFiles() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let api = "src/model.ts"
        try f.put(api, "export function count(n: string) { return n }")
        try f.commit("First")
        try f.put(api, "export function count(n: number) { return n }")
        try f.put("src/view.tsx", "import { count } from './model'\ncount(3)")
        let reader = Reader()
        let repo = Repository(path: f.url.path, slug: nil)
        let set = try await reader.changes(repo, .workingTree(f.url.path))
        let first = try #require(try await analyze(api, set))
        #expect(first.items.first?.related == [SemanticLocation("src/view.tsx", .right, 2)])
        try f.put("src/view.tsx", "export const empty = 0")
        let second = try #require(try await analyze(api, set))
        #expect(second.items.first?.related.isEmpty == true)
        try f.put(api, "export function count(n: string) { return n }")
        #expect(try await analyze(api, set) == nil)
    }

    @Test func routesAddedDeletedAndRenamedFilesAndRejectsPartialInput() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.put("tests/old.test.ts", "test('old scenario', () => {})")
        let sql = "ALTER TABLE users DROP COLUMN obsolete;"
        try f.put("start.sql", "CREATE TABLE users (id int PRIMARY KEY, obsolete text);\n")
        try f.commit("First")
        try f.git("rm", "tests/old.test.ts")
        try f.git("mv", "start.sql", "finish.sql")
        try f.put("finish.sql", "CREATE TABLE users (id int PRIMARY KEY, obsolete text);\n" + sql)
        try f.put("pkg/pnpm-lock.yaml", "packages:\n  library@1.3.0: {}\n")
        try f.put("too-big.sql", sql + String(repeating: " ", count: Command.limit))
        try f.commit("Second")
        let set = try await committed(f)
        let tests = try #require(try await analyze("tests/old.test.ts", set))
        #expect(tests.kind == .tests && tests.items.first?.action == .removed)
        let change = try #require(set.changes.first { $0.path == "finish.sql" })
        #expect(change.kind == .renamed)
        let report = try #require(try await SemanticDiff.analyze(change, in: set))
        #expect(report.kind == .schema && report.items.first?.level == .critical)
        #expect(report.items.first?.location == SemanticLocation("finish.sql", .right, 2))
        #expect(try await analyze("pkg/pnpm-lock.yaml", set)?.kind == .dependencies)
        #expect(try await analyze("too-big.sql", set) == nil)
    }

    @Test func readsWorkspaceExportsAndSkipsUnrelatedChains() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let api = "packages/shared/src/parse.ts"
        try f.put(
            "packages/shared/package.json", #"{"name":"@example/shared","exports":{"./utils":"./src/utils/index.ts"}}"#)
        try f.put(api, "export function parse(value: number) { return value }")
        try f.put("packages/shared/src/utils/index.ts", "export * from '../parse'")
        try f.put("apps/site/src/tool.ts", "import { parse } from '@example/shared/utils'\nparse(1)")
        try f.put("apps/bot/test.ts", "import { parse } from 'another/utils'\nparse(1)")
        try f.put("packages/shared/src/near.ts", "import { parse } from './parse'\nexport * from './elsewhere'")
        try f.put("packages/shared/src/irrelevant.ts", "import { b } from './near'\nexport const val = b()")
        try f.commit("First")
        try f.put(api, "export function parse(value: string) { return value }")
        try f.commit("Second")
        let set = try await committed(f)
        let report = try #require(try await analyze(api, set))
        let refs = try #require(report.items.first?.related)
        #expect(refs.contains(SemanticLocation("apps/site/src/tool.ts", .right, 2)))
        #expect(!refs.contains { $0.path.hasPrefix("apps/bot") })
        let input = try await SemanticDiff.callers(SemanticInput(api, after: "export const a = 1"), in: set)
        #expect(!input.peers.contains { $0.path.hasSuffix("/irrelevant.ts") })
    }

    @Test func handlesLineBreaksAndTabsInBlobNamesAndMissingSiblings() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let paths = ["a\nb.ts", "a\tb.ts", " spaces.ts", "missing.ts", "binary.ts", "empty.ts"]
        for path in paths.prefix(3) { try f.put(path, path) }
        try f.put("binary.ts", "zero\0byte")
        try f.put("empty.ts", "")
        try f.commit("Peers")
        try f.put("ok", "ok")
        try f.commit("Next")
        let set = try await committed(f)
        let batch = try await SemanticDiff.related(paths, in: set, side: .left, budget: 128 * 1024)
        #expect(batch.partial)
        #expect(batch.peers.count == 4)
        for name in paths.prefix(3) {
            #expect(batch.peers.first { $0.path == name }?.before == name)
        }
        #expect(batch.peers.first { $0.path == "empty.ts" }?.before == "")
    }

    @Test func largeMixedComparisonKeepsAdjacentBlobsSeparate() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let paths = (0..<26).map { "changes/revision-\($0).sql" }
        for (i, path) in paths.enumerated() {
            try f.put(path, "CREATE TABLE table_\(i) (item_id integer);")
        }
        try f.commit("Original tables")
        for (i, path) in paths.enumerated() {
            try f.put(path, "CREATE TABLE table_\(i) (item_id integer);\nALTER TABLE table_\(i) DROP COLUMN old_\(i);")
        }
        try f.put("changes/revision-3b.sql", String(repeating: " ", count: Command.limit + 10))
        try f.put("changes/revision-3c.sql", "a\0b")
        try f.commit("Remove obsolete columns")
        let set = try await committed(f)
        for i in [4, 2, 25, 22, 3, 0, 7, 14, 25] {
            let report = try #require(try await analyze(paths[i], set))
            #expect(
                report.items.contains {
                    $0.title.contains("old_\(i)") && $0.location == SemanticLocation(paths[i], .right, 2)
                })
        }
    }

    @Test func cancelledReadsDoNotPublish() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.put("file", "a")
        try f.commit("First")
        try f.put("migration.sql", "DROP TABLE old;")
        try f.commit("Next")
        let set = try await committed(f)
        let read = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await analyze("migration.sql", set)
        }
        await #expect(throws: CancellationError.self) { try await read.value }
        #expect(try await analyze("migration.sql", set) != nil)
    }

    private func committed(_ f: Fixture) async throws -> ChangeSet {
        try await LocalGit.changes(f.url.path, base: f.git("rev-parse", "HEAD^"), head: f.git("rev-parse", "HEAD"))
    }

    private func analyze(_ path: String, _ set: ChangeSet) async throws -> SemanticReport? {
        let change = try #require(set.changes.first { $0.path == path })
        #expect(SemanticDiff.supports(change))
        return try await SemanticDiff.analyze(change, in: set)
    }
}
