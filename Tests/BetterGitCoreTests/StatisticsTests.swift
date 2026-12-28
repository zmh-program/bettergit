import Testing

@testable import BetterGitCore

@Test func independentExclusions() {
    #expect(Category.matching("app/__tests__/foo.generated.ts") == [.tests, .generated])
    #expect(Category.matching("server/migrations/002.sql") == [.migrations])
    #expect(Category.matching("pnpm-lock.yaml") == [.lockfiles])
    #expect(Category.matching("docs/guide.md") == [.docs])
    #expect(Category.matching("src/latest.ts").isEmpty)
}

@Test func productionCounter() {
    let paths = [
        "tests/foo.generated.ts", "docs/summary.md", "migrations/a.sql", "yarn.lock", "src/contests/results.ts",
    ]
    let changes = paths.map {
        Change(path: $0, oldPath: nil, kind: .modified, additions: 10, deletions: 2, binary: false)
    }
    #expect(Stats(changes).net == 40)
    #expect(Stats(changes, excluding: [.tests]).net == 32)
    #expect(Stats(changes, excluding: [.generated, .tests]).net == 32)
    #expect(Stats(changes, excluding: Set(Category.allCases)).net == 8)
    #expect(Category.matching("FooTests/Core.swift") == [.tests])
    #expect(Category.matching("src/Contest.java").isEmpty)
    #expect(Category.matching("src/WidgetTest.java") == [.tests])
    #expect(Category.matching("web/foo.test.tsx") == [.tests])
}

@Test func categoryDetectionWorksInsideSubprojects() {
    for path in [
        "services/packages.lock.json", "mobile/gradle.lockfile", "api/go.work.sum", "infra/.terraform.lock.hcl",
    ] {
        #expect(Category.matching(path) == [.lockfiles])
    }
    for path in [
        "app/src/androidTest/java/Smoke.kt", "module/src/testFixtures/kotlin/Accounts.kt",
        "web/__fixtures__/input.json", "src/__mocks__/store.ts",
    ] {
        #expect(Category.matching(path) == [.tests])
    }
    #expect(Category.matching("module/testFixtures/gradle.lockfile") == [.tests, .lockfiles])
    #expect(Category.matching("src/LockfileReader.swift").isEmpty)
    #expect(Category.matching("app/src/main/AndroidTestRun.kt").isEmpty)
}
