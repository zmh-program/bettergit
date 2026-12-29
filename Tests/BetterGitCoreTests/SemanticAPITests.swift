import Testing

@testable import BetterGitCore

@Test func semanticAPIDetectsPublicContractAndItsConsumers() throws {
    let input = SemanticInput(
        "src/api.ts",
        before: """
            export interface Options { token?: string; cache: boolean }
            export async function load<T>(id: T, options: Options): Promise<T> { return id }
            """,
        after: """
            export interface Options {
                token: string;
                retries: number;
            }
            export async function load<T>(
                id: T, options: Options,
            ): Promise<T | null> {
                return null
            }
            """,
        peers: [
            SemanticPeer(
                "src/routes/page.tsx",
                after: """
                    import { load as query, type Options } from '../api.js'
                    const x: Options = { token: "1" }
                    await query('id', x)
                    """),
            SemanticPeer("src/other.ts", after: "import { load } from './elsewhere'; load()"),
        ])
    let report = try #require(SemanticAPI.analyze(input))
    #expect(report.kind == .api)
    #expect(Set(report.items.map(\.title)) == ["Options.cache", "Options.retries", "Options.token", "load"])
    let load = try #require(report.items.first { $0.title == "load" })
    #expect(load.location == SemanticLocation(input.path, .right, 5, endLine: 7))
    #expect(load.action == .changed)
    #expect(load.before?.contains("Promise<T>") == true)
    #expect(load.after?.contains("Promise<T | null>") == true)
    #expect(load.related == [SemanticLocation("src/routes/page.tsx", .right, 3)])
    let removed = try #require(report.items.first { $0.title == "Options.cache" })
    #expect(removed.location == SemanticLocation(input.path, .left, 1))
    #expect(removed.action == .removed)
    #expect(
        removed.related == [
            SemanticLocation("src/routes/page.tsx", .right, 2), SemanticLocation(input.path, .right, 6),
        ])
    #expect(SemanticAPI.prepare(input)?.needsCallers == true)
}

@Test func semanticAPIIgnoresImplementationDetails() {
    let input = SemanticInput(
        "src/view.tsx",
        before: """
            export function get<T extends { id: number }>(x: T): { value: T } { return {value:x} }
            export interface A { one: string; two?: 'x' }
            export const render = (model: A) => <p>{model.one}</p>
            """,
        after: """
            // export interface Fake { changed: true }
            const example = "export function fake(id: string) {"
            /* This is a comment with braces } */
            function local(x: number) {}
            export function get<T extends { id: number }>(
                x: T,
            ): { value: T } {
                const matcher = /[}{]/g
                return { value: x }
            }
            export interface A {
                two?: "x",
                one:string,
            }
            export const render=(model:A)=> <div>{model.two}</div>
            """)
    #expect(SemanticAPI.analyze(input) == nil)
    #expect(SemanticAPI.prepare(input) == nil)
}

@Test func semanticAPIFollowsBarrelsAndNamespaces() throws {
    let input = SemanticInput(
        "app/src/lib/index.ts",
        before: "export const parse = (v: string) => v",
        after: "export const parse = (v: Uint8Array) => v[0]",
        peers: [
            SemanticPeer(
                "app/src/reader.ts",
                after: """
                    import * as api from './public'
                    api.read(bytes)
                    api.other(bytes)
                    const example = 'api.read()'
                    """),
            SemanticPeer("app/src/public.ts", after: "export { parse as read } from './lib'"),
            SemanticPeer("app/src/x.ts", after: "import { parse } from '@/lib';\nparse(data)"),
            SemanticPeer("app/other/x.ts", after: "import { parse } from './lib'; parse()"),
        ], partial: true)
    let report = try #require(SemanticAPI.analyze(input))
    #expect(report.partial)
    #expect(SemanticAPI.prepare(input)?.needsCallers == true)
    #expect(report.items.first?.related.contains(SemanticLocation("app/src/reader.ts", .right, 2)) == true)
    #expect(report.items.first?.related.contains(SemanticLocation("app/src/x.ts", .right, 2)) == true)
    #expect(report.items.first?.related.contains(where: { $0.path == "app/other/x.ts" }) == false)
}

@Test func semanticAPITracksDeletedAndRenamedDefaultExports() throws {
    let source = "export default function download(path: string): Promise<void> { return run(path) }"
    let deleted = SemanticInput(
        "src/old.ts", before: source,
        peers: [SemanticPeer("src/app.ts", before: "import fetch from './old'\nfetch(path)")])
    let item = try #require(SemanticAPI.analyze(deleted)?.items.first)
    #expect(item.action == .removed)
    #expect(item.location == SemanticLocation("src/old.ts", .left, 1))
    #expect(item.related == [SemanticLocation("src/app.ts", .left, 2)])
    let moved = SemanticInput("src/new.ts", before: source, after: source, oldPath: "src/old.ts")
    #expect(SemanticAPI.analyze(moved) == nil)
}

@Test func semanticAPIHandlesTypeObjectsOverloadsAndClasses() throws {
    let input = SemanticInput(
        "src/domain.ts",
        before: """
            export type State<T> = { value: T; meta: { ok: boolean } }
            export class Cache {
                private max = 10
                read<T>(key: string): T { return get(key) }
            }
            export function foo(v: boolean): number;
            export function foo(v: string): string;
            """,
        after: """
            export type State<T> = { value: T | null; meta: { ok: boolean } }
            export class Cache {
                private limit = 20
                read<T>(key: number): T { return fetch(key) }
            }
            export function foo(v: boolean): number;
            export function foo(v: Uint8Array): string;
            """)
    let items = try #require(SemanticAPI.analyze(input)?.items)
    #expect(Set(items.map(\.title)) == ["State.value", "Cache.read", "foo"])
    #expect(items.allSatisfy { $0.action == .changed })
    #expect(items.first { $0.title == "foo" }?.location?.line == 7)
}

@Test func semanticAPIRejectsTruncatedDeclarations() {
    let incomplete = SemanticInput("src/foo.ts", before: "export interface A {}", after: "export interface A {")
    #expect(SemanticAPI.analyze(incomplete) == nil)
}

@Test func semanticAPILocalExportsUseTheirLocalNamesAndAliasedImports() throws {
    let input = SemanticInput(
        "src/main.ts",
        before: "function work(x: number) {}\nexport { work as run }\nwork(1)",
        after: "function work(x: string) {}\nexport { work as run }\nwork('one')",
        peers: [
            SemanticPeer(
                "src/ui.ts",
                after: """
                    import { run } from './main'
                    const ignored = obj.run(1)
                    const delayed = () => import('./lib')
                    run('one')
                    """)
        ])
    let item = try #require(SemanticAPI.analyze(input)?.items.first)
    #expect(item.title == "run")
    #expect(item.related == [SemanticLocation("src/ui.ts", .right, 4), SemanticLocation(input.path, .right, 3)])
}

@Test func semanticAPIPublicReexportsAndDefaultArrow() throws {
    let input = SemanticInput(
        "src/index.ts",
        before: "export { load as open } from './io'\nexport default (id: number) => id",
        after: "export { load as open } from './fs'\nexport default (id: string) => String(id)",
        peers: [
            SemanticPeer("src/test.ts", after: "import fn, { open } from './index'\nopen(fn('item'))")
        ])
    let items = try #require(SemanticAPI.analyze(input)?.items)
    #expect(Set(items.map(\.title)) == ["open", "default"])
    #expect(items.allSatisfy { $0.action == .changed })
    #expect(items.allSatisfy { $0.related == [SemanticLocation("src/test.ts", .right, 2)] })
}

@Test func semanticAPIResolvesOnlyLocalModules() {
    #expect(APIReferences.resolve("./config", from: "src/run.ts") == "src/config")
    #expect(APIReferences.resolve("@/types", from: "app/src/folder/test.ts") == "app/src/types")
    #expect(APIReferences.resolve("./lib/index.js", from: "src/run.ts") == "src/lib")
    #expect(APIReferences.resolve("../../app.ts", from: "src/run.ts") == nil)
    #expect(APIReferences.resolve("other", from: "src/run.ts") == nil)
}

@Test func semanticAPILimitsLongListsOfUsesAndKeepsSourceLines() throws {
    let source = "import { run } from './run'\n" + String(repeating: "run(1)\n", count: 30)
    let input = SemanticInput(
        "run.ts", after: "export function run(n: number) {}",
        peers: [SemanticPeer("client.ts", after: source)])
    let report = try #require(SemanticAPI.analyze(input))
    #expect(report.partial)
    let related = try #require(report.items.first?.related)
    #expect(related.count == 24)
    #expect(related.first?.line == 2)
    #expect(related.last?.line == 25)
}

@Test func semanticAPIExcludesStaleAndShadowedUses() throws {
    let input = SemanticInput(
        "src/value.ts",
        before: "export function load(id: string) { return id }\nload('1')",
        after: "export function load(id: number) { return id }",
        peers: [
            SemanticPeer(
                "src/run.ts",
                after: """
                    import { load } from './value'
                    function test(load: () => string) { return load() }
                    const fake = (load: () => void) => load()
                    const actual = 3 * load(1)
                    """)
        ])
    let result = try #require(SemanticAPI.analyze(input))
    #expect(result.items.first?.related == [SemanticLocation("src/run.ts", .right, 4)])
    let changed = SemanticInput(input.path, before: input.before, after: input.after)
    #expect(SemanticAPI.analyze(changed)?.items.first?.related.isEmpty == true)
}

@Test func semanticAPIWildcardChangesDescribeExportRulesWithoutGuessingSymbols() throws {
    let star = "export * from './impl'"
    let named = "export { foo } from './impl'"
    for (before, after) in [(star, named), (named, star), (star, "export type * from './impl'")] {
        let input = SemanticInput("src/index.ts", before: before, after: after)
        let report = try #require(SemanticAPI.analyze(input))
        #expect(report.partial)
        #expect(report.items.count == 1)
        let item = try #require(report.items.first)
        #expect(item.action == .changed)
        #expect(item.before?.contains("./impl") == true)
        #expect(item.after?.contains("./impl") == true)
        #expect(item.detail.contains("Wildcard"))
        #expect(SemanticAPI.prepare(input)?.needsCallers == false)
        #expect(item.related.isEmpty)
        #expect(item.location == SemanticLocation(input.path, .right, 1))
    }
}

@Test func semanticAPITypeOnlyExportsKeepPublicAliases() throws {
    for suffix in ["", " from './impl'"] {
        let regular = "export { load as run }" + suffix
        let typed = "export type { load as run }" + suffix
        let inline = "export { type load as run }" + suffix
        let input = SemanticInput("src/index.ts", before: regular, after: typed)
        let item = try #require(SemanticAPI.analyze(input)?.items.first)
        #expect(item.title == "run")
        #expect(item.action == .changed)
        #expect(item.before?.contains("export type") == false)
        #expect(item.after?.contains("export type") == true)
        #expect(SemanticAPI.analyze(SemanticInput(input.path, before: inline, after: typed)) == nil)
    }
}

@Test func semanticAPIBlockDeclarationsHideImportsOnlyLocally() throws {
    let peer = SemanticPeer(
        "src/index.ts",
        after: """
            import { go } from './api'
            function local() {
                const go = () => 10
                go()
            }
            go("x")
            if (ready) {
                function go() {}
                go()
            }
            go("y")
            """)
    let input = SemanticInput(
        "src/api.ts", before: "export function go(s: string) {}",
        after: "export function go(s: string, t?: number) {}", peers: [peer])
    let item = try #require(SemanticAPI.analyze(input)?.items.first)
    #expect(item.related == [SemanticLocation(peer.path, .right, 6), SemanticLocation(peer.path, .right, 11)])
}

@Test func semanticAPILiteralConstantsAndDerivedValues() throws {
    let input = SemanticInput(
        "src/dates.ts",
        before: """
            export const LIMIT = -1
            export const derived = 1 + f()
            """,
        after: """
            export const LIMIT = 3.14
            export const UNKNOWN_MEMORY_DATE_KEY = "unknown";
            export const derived = 4 + f()
            export const enabled = true as const
            """,
        peers: [
            SemanticPeer(
                "src/timeline.tsx",
                after: "import { UNKNOWN_MEMORY_DATE_KEY } from './dates'\nif (id === UNKNOWN_MEMORY_DATE_KEY) render()"
            )
        ])
    let items = try #require(SemanticAPI.analyze(input)?.items)
    #expect(items.map(\.title) == ["LIMIT", "UNKNOWN_MEMORY_DATE_KEY", "enabled"])
    let item = try #require(items.first { $0.title == "UNKNOWN_MEMORY_DATE_KEY" })
    #expect(item.location == SemanticLocation("src/dates.ts", .right, 2))
    #expect(item.related == [SemanticLocation("src/timeline.tsx", .right, 2)])
    #expect(item.after?.contains("\"unknown\"") == true)
}

@Test func semanticAPIPreparedAnalysisBindsCurrentPeersAndRejectsStaleInput() throws {
    let path = "packages/lib/src/index.ts"
    let source = "export function read() {}"
    let prepared = try #require(SemanticAPI.prepare(SemanticInput(path, after: source)))
    let caller = SemanticPeer("apps/ui.ts", after: "import { read } from '@lib/main';\nread()")
    var input = SemanticInput(path, after: source, peers: [caller])
    input.modules = ["@lib/main": APITokens.module(path)]
    let report = try #require(SemanticAPI.analyze(input, prepared: prepared))
    #expect(report == SemanticAPI.analyze(input))
    #expect(report.items.first?.related == [SemanticLocation(caller.path, .right, 2)])
    #expect(SemanticAPI.analyze(SemanticInput(path, before: source, after: source), prepared: prepared) == nil)
}

@Test func semanticAPIUsesTheOriginalWorkspaceMapForDeletedSources() throws {
    let path = "packages/legacy/src/index.ts"
    let caller = SemanticPeer("app/ui.ts", before: "import { read } from '@lib/reader';\nread()")
    var input = SemanticInput(path, before: "export function read() {}", peers: [caller])
    input.modules = ["@lib/reader": "packages/current/src"]
    input.oldModules = ["@lib/reader": APITokens.module(path)]
    let item = try #require(SemanticAPI.analyze(input)?.items.first)
    #expect(item.related == [SemanticLocation(caller.path, .left, 2)])
}
