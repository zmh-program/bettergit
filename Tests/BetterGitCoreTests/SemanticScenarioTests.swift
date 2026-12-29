import Foundation
import Testing

@testable import BetterGitCore

private func scenarios(_ old: String? = nil, _ new: String?, path: String = "tests/spec.ts") -> SemanticReport? {
    SemanticScenarios.analyze(SemanticInput(path, before: old, after: new))
}

@Test func scenariosMatchSuitesAndMapBothSidesOfRenames() throws {
    let old = """
        describe("Billing", () => {
          it("refunds", () => {
            expect(credit).toBe(42);
          });
          it("issues receipts", receiptTest);
        });
        describe("Sync", () => { it("refunds", other); });
        """
    let new = old.replacingOccurrences(of: "42", with: "43")
        .replacingOccurrences(of: "issues receipts", with: "rejects invalid accounts")
    let result = try #require(
        SemanticScenarios.analyze(SemanticInput("new.ts", before: old, after: new, oldPath: "old.ts")))
    #expect(result.kind == .tests)
    #expect(!result.partial)
    #expect(result.items.count == 3)
    let change = try #require(result.items.first { $0.action == .changed })
    #expect(change.group == "Billing")
    #expect(change.title == "refunds")
    #expect(change.location == SemanticLocation("new.ts", .right, 2, endLine: 4))
    #expect(change.related == [SemanticLocation("old.ts", .left, 2, endLine: 4)])
    let removed = try #require(result.items.first { $0.action == .removed })
    #expect(removed.title == "issues receipts")
    #expect(removed.location == SemanticLocation("old.ts", .left, 5))
    #expect(result.items.first { $0.action == .added }?.title == "rejects invalid accounts")
}

@Test func scenariosIncludeNestedFocusPendingAndParameterizedTables() throws {
    let original = """
        test.describe("Mobile", () => {
          describe("sign in", () => {
            it.each([
              ["new", 0], ["away", 1],
            ] as const)(
              "loads %s", async (key, index) => {
                expect(read(key)).toEqual(index)
              })
            test("returns", body)
          })
        })
        """
    let new = original.replacingOccurrences(of: #"describe("sign in"#, with: #"describe.skip("sign in"#)
    let cases = try #require(scenarios(original, new)).items
    #expect(cases.map(\.title) == ["loads %s", "returns"])
    #expect(cases.allSatisfy { $0.group.contains("Mobile") && $0.group.contains("sign in") })
    #expect(cases.allSatisfy { $0.action == .changed && $0.after == "Skipped" && $0.level == .attention })
    #expect(cases.first?.location == SemanticLocation("tests/spec.ts", .right, 3, endLine: 8))
    let revised = original.replacingOccurrences(of: "away", with: "idle")
    #expect(scenarios(original, revised)?.items.map(\.title) == ["loads %s"])
    let focused = try #require(scenarios(nil, "test.only('focus', fn); it.todo('later');"))
    #expect(focused.items.map(\.after) == ["Only", "Todo"])
}

@Test func scenariosIgnoreQuotedCodeRegexCommentsAndFormatting() throws {
    let tricky = #"""
        /* it('no', wrong) */
        const source = `test("not a test", fail)`
        const regex = /it\("fake",\s*\{\)/g
        // test("ignored", fail)
        matcher.test("no", extra)
        it("real \"thing\"", () => { expect(")").toMatch(/}/) })
        """#
    let real = try #require(scenarios(nil, tricky)).items
    #expect(real.map(\.title) == [#"real "thing""#])
    #expect(real.first?.location?.line == 6)
    let tidy = tricky.replacingOccurrences(of: "expect", with: "\n  /* expect */ expect")
    #expect(scenarios(tricky, tidy) == nil)
    #expect(scenarios("it('x', fn)", "it('x', () => {") == nil)
    #expect(scenarios(nil, "test(`case ${name}`, fn)") == nil)
    #expect(scenarios(nil, "test('prefix ' + name, fn)") == nil)
    #expect(scenarios(nil, "test('x', fn)", path: "foo.txt") == nil)
}

@Test func scenariosKeepUnrepresentedSuiteInputsVisibleAlongsideNewTests() throws {
    let old = "describe.each([1,2])('suite %i', n => { it('a', fn); })"
    let added = "describe.each([1, 2,])('suite %i', n => { it('a', fn); it('b', fn); })"
    let reduced = added.replacingOccurrences(of: "[1, 2,]", with: "[1]")
    let report = try #require(scenarios(old, reduced))
    #expect(report.partial)
    #expect(report.items.map(\.title) == ["b"])
    #expect(report.items.first?.action == .added)
    #expect(scenarios(old, added)?.partial == false)
    #expect(scenarios(added, reduced) == nil)
    let conditional = old.replacingOccurrences(of: "each([1,2])", with: "skipIf(offline)")
    let revised = added.replacingOccurrences(of: "each([1, 2,])", with: "skipIf(disabled)")
    #expect(scenarios(conditional, revised)?.partial == true)
}

@Test func scenariosAccountForDuplicateNamesAndUnrepresentedHelpers() throws {
    let old = "it('works', a); it('works', b);"
    let reordered = "it('works', b); it('works', a);"
    #expect(scenarios(old, reordered) == nil)
    let fewer = try #require(scenarios(old, "it('works', b);"))
    #expect(fewer.items.map(\.action) == [.removed])
    let mixed = try #require(scenarios(old, old + "beforeEach(reset); test('new', fn); test(name, fn)"))
    #expect(mixed.partial)
    #expect(mixed.items.map(\.title) == ["new"])
    #expect(scenarios(old, old + "beforeEach(reset);") == nil)
}

@Test func scenariosFindSwiftTestsAndXCTestCasesWithAttributes() throws {
    let original = #"""
        @Suite("Search")
        struct SearchTests {
            @Test(
                "finds a match", arguments: ["one", "two"])
            @MainActor
            func matches(_ name: String) async throws {
                let fixture = "func testNotReal() {}"
                #expect(found(name))
            }
            @Test func resets() {}
        }
        final class AccountTests: XCTestCase {
            func testOpen() async throws { XCTAssertTrue(true) }
            func testHelper(_ value: String) {}
        }
        """#
    let cases = try #require(scenarios(nil, original, path: "Cases.swift")).items
    #expect(cases.map(\.title) == ["finds a match", "resets", "testOpen"])
    #expect(cases.map(\.group) == ["Search", "Search", "AccountTests"])
    #expect(cases.first?.location == SemanticLocation("Cases.swift", .right, 3, endLine: 9))
    let skipped = original.replacingOccurrences(of: "@Test func", with: #"@Test(.disabled("pending")) func"#)
    let item = try #require(scenarios(original, skipped, path: "Cases.swift")?.items.first)
    #expect(item.action == .changed && item.level == .attention && item.after == "Skipped")
}

@Test func scenariosTrackAsyncPythonCasesAndDecorationRanges() throws {
    let path = "test_signin.py"
    let source = """
        class TestLogin:
            @pytest.mark.parametrize("user", ["a", "b"])
            async def test_signin(self, user):
                '''def test_fake():'''
                assert await valid(user)

        def test_logout():
            assert logout()
        """
    let cases = try #require(scenarios(source, nil, path: path)).items
    #expect(cases.map(\.title) == ["test_signin", "test_logout"])
    #expect(cases.first?.group == "TestLogin")
    #expect(cases.first?.location == SemanticLocation(path, .left, 2, endLine: 5))
    #expect(cases.last?.location == SemanticLocation(path, .left, 7, endLine: 8))
    let new = source.replacingOccurrences(of: "def test_logout", with: "@pytest.mark.skip\ndef test_logout")
    #expect(scenarios(source, new, path: path)?.items.first?.after == "Skipped")
}

@Test func scenariosMatchGoTestFunctionsAndIgnoreUnrelatedDeclarations() throws {
    let source = """
        func TestRead(t *testing.T) {
            t.Log(`func TestNotReal(t *testing.T) {}`)
            if !ok { t.Fail() }
        }
        func TestHelper(s string) {}
        func Testing() {}
        """
    let result = try #require(scenarios(nil, source, path: "read_test.go"))
    #expect(result.items.map(\.title) == ["TestRead"])
    #expect(result.items.first?.location == SemanticLocation("read_test.go", .right, 1, endLine: 4))
}

@Test func scenariosHandleJUnitMetadataAndKotlinDisplayNames() throws {
    let java = """
        class SyncTest {
            @Disabled("pending")
            @DisplayName("keeps local changes")
            @org.junit.jupiter.api.Test public void keepsChanges() throws IOException {
                assertTrue(sync());
            }
        }
        """
    let removed = try #require(scenarios(java, nil, path: "SyncTest.java")?.items.first)
    #expect(removed.title == "keeps local changes" && removed.group == "SyncTest")
    #expect(removed.before == "Skipped" && removed.after == nil)
    #expect(removed.location == SemanticLocation("SyncTest.java", .left, 2, endLine: 6))
    let kotlin = "class LoginTest { @Test fun `invalid state`() = runTest { check(valid()) } }"
    #expect(scenarios(nil, kotlin, path: "LoginTest.kt")?.items.first?.title == "invalid state")
}

@Test func scenariosIgnoreEquivalentFormattingOfTypedParameterizedTests() throws {
    let before = "it.each<[string, number]>([['a', 1]])('reads %s', (k, v) => { check(k, v) })"
    let after = #"it.each<[string, number]>([["a", 1],])("reads %s", (k, v) => { check(k, v); });"#
    #expect(scenarios(nil, before)?.items.first?.title == "reads %s")
    #expect(scenarios(before, after) == nil)
    let mixed = SemanticInput("x.spec.ts", after: after, partial: true)
    #expect(SemanticScenarios.analyze(mixed)?.partial == true)
    #expect(SemanticScenarios.supports("XTest.kt"))
    #expect(!SemanticScenarios.supports("test.json"))
}

@Test func scenariosCannotEscapeNestedStringFixtures() throws {
    let source = #"""
        const sample = `markdown ${format(`it('not real', fn)`)}`
        test("real", async () => { return `dynamic ${read("}")}` })
        """#
    #expect(scenarios(nil, source)?.items.map(\.title) == ["real"])
    let swift = #"""
        @Test func works() {
            let message = "\(render("func testNotReal() {}"))"
        }
        """#
    #expect(scenarios(nil, swift, path: "Case.swift")?.items.map(\.title) == ["works"])
}

@Test func scenariosAvoidFalseChangesAcrossDynamicNamesAndIncoherentSnapshots() {
    let known = "test('charge', fn)"
    let dynamic = "test(nameFor(row), fn)"
    #expect(scenarios(known, dynamic) == nil)
    #expect(scenarios(dynamic, known) == nil)
    #expect(scenarios(known, known + " /* interrupted") == nil)
    #expect(scenarios(known, String(repeating: " ", count: 2_000_001)) == nil)
    #expect(scenarios(known, "test('open', () => {") == nil)
}
