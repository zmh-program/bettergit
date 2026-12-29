import Foundation
import Testing

@testable import BetterGitCore

private func lockChanges(_ before: String?, _ after: String?) -> SemanticReport? {
    SemanticLock.analyze(SemanticInput("pnpm-lock.yaml", before: before, after: after, oldPath: "old/pnpm-lock.yaml"))
}

@Test func lockSeparatesWorkspaceChangesFromTransitiveVersions() throws {
    let before = """
        lockfileVersion: '9.0'
        importers:
          apps/site:
            dependencies:
              '@vendor/lib':
                specifier: ^1.0.0
                version: 1.2.9(vue@3.2.1)
          apps/service:
            devDependencies:
              '@vendor/lib':
                specifier: ^1.0.0
                version: 1.2.9
        packages:
          '@vendor/lib@1.2.9': {}
          helper@4.0.0: {}
        snapshots:
          '@vendor/lib@1.2.9(vue@3.2.1)':
            dependencies:
              helper: 4.0.0
          helper@4.0.0: {}
        """
    let after = before.replacingOccurrences(of: "1.2.9(", with: "1.2.10(")
        .replacingOccurrences(of: "  helper@4.0.0: {}", with: "  helper@3.0.1: {}")
        .replacingOccurrences(of: "helper: 4.0.0", with: "helper: 3.0.1")
        .replacingOccurrences(of: "packages:", with: "packages:\n  '@vendor/lib@1.2.10': {}")
    let report = try #require(lockChanges(before, after))
    #expect(report.kind == .dependencies && !report.partial)
    #expect(report.items.map(\.title) == ["@vendor/lib", "helper"])
    let direct = try #require(report.items.first)
    #expect(direct.group == "Direct" && direct.action == .upgraded)
    #expect(direct.before == "1.2.9" && direct.after == "1.2.10")
    #expect(direct.detail.contains("apps/site"))
    #expect(direct.location == SemanticLocation("pnpm-lock.yaml", .right, 7))
    let transitive = try #require(report.items.last)
    #expect(transitive.group == "Transitive" && transitive.action == .downgraded)
    #expect(transitive.level != .normal)
    #expect(transitive.location == SemanticLocation("pnpm-lock.yaml", .right, 16))
    #expect(lockChanges(before, after) == report)
}

@Test func lockIgnoresOnlyPeerAndOrderingNoise() {
    let before = """
        importers:
          .:
            dependencies:
              renderer:
                specifier: ^1
                version: 1.0.0(peer@2.0.0)
        snapshots:
          renderer@1.0.0(peer@2.0.0): {}
          renderer@1.0.0(peer@3.0.0): {}
        """
    let after = before.replacingOccurrences(of: "peer@2.0.0", with: "peer@4.0.0")
    #expect(lockChanges(before, after) == nil)
    #expect(lockChanges("packages:\n  a@1.2.3: {}\n  b@1.2.3: {}", "packages:\n  b@1.2.3: {}\n  a@1.2.3: {}") == nil)
}

@Test func lockHandlesAddedAndRemovedFilesWithRenamesAndCRLF() throws {
    let lock = "importers:\r\n\r\n  .:\r\n    optionalDependencies:\r\n      workspace: link:../local\r\n"
    let removed = try #require(lockChanges(lock, nil)?.items.first)
    #expect(removed.action == .removed && removed.before == "link:../local" && removed.after == nil)
    #expect(removed.location == SemanticLocation("old/pnpm-lock.yaml", .left, 5))
    let added = try #require(lockChanges(nil, lock)?.items.first)
    #expect(added.action == .added && added.detail.lowercased().contains("optional"))
    #expect(added.location == SemanticLocation("pnpm-lock.yaml", .right, 5))
}

@Test func lockHandlesLegacyScopedNamesAndAliases() throws {
    let lock = """
        lockfileVersion: 5.4
        dependencies:
          legacy: /@vendor/core/1.0.0_peer@2.0.0
          normal: 1.0.0_peer@2.0.0
        packages:
          /@vendor/core/1.0.0_peer@2.0.0: {}
          /normal/1.0.0_peer@2.0.0: {}
          /@vendor/utility/2.0.0: {}
        """
    let report = try #require(lockChanges(nil, lock))
    #expect(report.items.count == 3)
    #expect(report.items.first { $0.title == "legacy" }?.after == "@vendor/core@1.0.0")
    #expect(report.items.first { $0.title == "normal" }?.after == "1.0.0")
    #expect(report.items.first { $0.title == "@vendor/utility" }?.group == "Transitive")
}

@Test func lockDoesNotInventPairingBetweenParallelVersions() throws {
    let before = "packages:\n  /lib@1.0.0: {}\n  /lib@2.0.0: {}\n  /lib@3.0.0: {}"
    let after = "packages:\n  /lib@1.0.1: {}\n  /lib@2.0.0: {}\n  /lib@3.0.1: {}"
    let items = try #require(lockChanges(before, after)?.items)
    #expect(items.map(\.action) == [.removed, .removed, .added, .added])
    #expect(items.compactMap(\.before) == ["1.0.0", "3.0.0"])
    #expect(items.compactMap(\.after) == ["1.0.1", "3.0.1"])
}

@Test func lockComparesSemverIncludingPrereleasesAndLocalReferences() throws {
    let before = """
        dependencies:
          a: 1.0.0-beta.2
          b: 1.0.0
          c: link:../old
          d: 3.0.0+build.1
          e: 1.0.0-rc.1
        """
    let after = """
        dependencies:
          a: 1.0.0-beta.11
          b: 1.0.0-rc.1
          c: link:../new
          d: 3.0.0+build.2
          e: 1.0.0
        """
    let items = try #require(lockChanges(before, after)?.items)
    #expect(items.map(\.action) == [.upgraded, .downgraded, .changed, .changed, .upgraded])
}

@Test func lockKeepsResolvedAliasesAndRangeOnlyChangesDistinct() throws {
    let before = """
        importers:
          .:
            dependencies:
              alias:
                specifier: npm:@vendor/core@^2.0.0
                version: '@vendor/core@2.0.1'
        packages:
          '@vendor/core@2.0.1': {}
        """
    let range = before.replacingOccurrences(of: "^2.0.0", with: "~2.0.0")
    let entry = try #require(lockChanges(before, range)?.items.first)
    #expect(entry.action == .changed && entry.title == "alias")
    #expect(entry.location?.line == 5)
    #expect(entry.before?.contains("^2.0.0") == true && entry.after?.contains("~2.0.0") == true)
    let upgrade = before.replacingOccurrences(of: "2.0.1", with: "2.1.0")
    let items = try #require(lockChanges(before, upgrade)?.items)
    #expect(items.map(\.action) == [.upgraded])
    #expect(items.first?.after == "@vendor/core@2.1.0")
}

@Test func lockAvoidsMassRemovalsForUnreadableSides() {
    let lock = "packages:\n  core@1.0.0: {}"
    #expect(lockChanges(lock, "not a lockfile") == nil)
    #expect(lockChanges(lock, "packages:\n<<<<<<< ours\n=======\n>>>>>>> theirs") == nil)
    #expect(lockChanges(lock, "packages: {core@2.0.0: {}}") == nil)
    #expect(lockChanges(lock, "dependencies:\n  core:\n    specifier: ^2") == nil)
}

@Test func lockShowsOnlyVerifiedTransitiveParents() throws {
    let before = """
        packages:
          parent@1.0.0: {}
          other@2.0.0: {}
          helper@2.0.0: {}
        snapshots:
          parent@1.0.0:
            dependencies:
              helper: 2.0.0
          other@2.0.0: {}
        """
    let after = before.replacingOccurrences(
        of: "  other@2.0.0: {}\n  helper@2.0.0: {}",
        with: "  other@2.0.0: {}\n  helper@2.0.0: {}\n  helper@3.0.0: {}"
    ).replacingOccurrences(
        of: "  other@2.0.0: {}",
        with: "  other@2.0.0:\n    optionalDependencies:\n      helper: 3.0.0(peer@4.0.0)"
    )
    let items = try #require(lockChanges(before, after)?.items)
    #expect(items.count == 1)
    #expect(items.first?.detail == "via other")
    #expect(lockChanges(after, before)?.items.first?.detail == "via other")
}

@Test func lockTreatsPureFormatMigrationsAsUnchanged() {
    let before = """
        lockfileVersion: 5.4
        specifiers:
          lib: ^1
        dependencies:
          lib: 1.2.3
        packages:
          /lib/1.2.3: {}
        """
    let after = """
        lockfileVersion: '9.0'
        importers:
          .:
            dependencies:
              lib:
                specifier: ^1
                version: 1.2.3
        packages:
          lib@1.2.3: {}
        """
    #expect(lockChanges(before, after) == nil)
}

@Test func lockSupportsCompactDeclarationsAndIgnoresInlineComments() throws {
    let source = """
        importers:
          .:
            dependencies:
              lib: {specifier: ^1, version: 1.2.3} # resolved
        packages:
          lib@1.2.3: {}
        """
    let items = try #require(lockChanges(nil, source)?.items)
    #expect(items.count == 1)
    #expect(items.first?.after == "1.2.3")
}

@Test func lockHandlesLegacyWorkspaceRangesEvenWithUnusualPackageKeys() throws {
    let before = """
        importers:
          packages/ui:
            specifiers:
              lib: ^1
            dependencies:
              lib: 1.0.0
        packages:
          unusual:
            resolution: {directory: ../source}
        """
    let after = before.replacingOccurrences(of: "^1", with: "~1")
    let report = try #require(lockChanges(before, after))
    #expect(report.partial)
    #expect(report.items.map(\.action) == [.changed])
    #expect(report.items.first?.location?.line == 4)
}

@Test func lockRejectsMalformedDirectDeclarationsAndKeepsScopeMoves() throws {
    let source = "dependencies:\n  util: 1.0.0"
    #expect(lockChanges(source, "dependencies:\n  util: {") == nil)
    #expect(lockChanges(source, "dependencies:\n  util: 1.0.1\n  util: 1.0.2") == nil)
    let moved = try #require(lockChanges(source, "devDependencies:\n  util: 1.0.0")?.items.first)
    #expect(moved.action == .changed && moved.detail.contains("Runtime") && moved.detail.contains("Dev"))
}

@Test func lockSurfacesPatchedCodeOnceAlongsideUnrelatedUpgrades() throws {
    let before = """
        lockfileVersion: '9.0'
        patchedDependencies:
          '@vendor/lib@1.0.0':
            hash: oldhash
            path: patches/lib.patch
        importers:
          .:
            dependencies:
              '@vendor/lib':
                version: 1.0.0(patch_hash=oldhash)(peer@5.0.0)
              other: 2.0.0
        packages:
          '@vendor/lib@1.0.0': {}
        snapshots:
          '@vendor/lib@1.0.0(patch_hash=oldhash)(peer@5.0.0)': {}
          nested@1.0.0(@vendor/lib@1.0.0(patch_hash=oldhash)): {}
        """
    let after = before.replacingOccurrences(of: "oldhash", with: "newhash")
        .replacingOccurrences(of: "other: 2.0.0", with: "other: 2.0.1")
    let report = try #require(lockChanges(before, after))
    #expect(!report.partial)
    #expect(report.items.count == 2 && report.items.contains { $0.action == .upgraded })
    let patch = try #require(report.items.first { $0.title == "@vendor/lib" })
    #expect(patch.group == "Direct" && patch.action == .changed && patch.level != .normal)
    #expect(patch.before == "oldhash" && patch.after == "newhash")
    #expect(patch.detail.contains("Patch") && patch.detail.contains("1.0.0"))
    #expect(patch.location == SemanticLocation("pnpm-lock.yaml", .right, 4))
}

@Test func lockReportsStandalonePatchSuffixChangesAndRemoval() throws {
    let previous = "snapshots:\n  lib@1.0.0(patch_hash=old): {}"
    let current = "snapshots:\n  lib@1.0.0(patch_hash=new): {}"
    let item = try #require(lockChanges(previous, current)?.items.first)
    #expect(item.group == "Transitive" && item.after == "new")
    let patchRemoved = try #require(lockChanges(previous, "snapshots:\n  lib@1.0.0: {}")?.items.first)
    #expect(patchRemoved.location == SemanticLocation("old/pnpm-lock.yaml", .left, 2))
    #expect(patchRemoved.action == .changed && patchRemoved.before == "old" && patchRemoved.after == nil)
    let direct = "dependencies:\n  lib: 1.0.0(patch_hash=old)"
    #expect(lockChanges(direct, direct.replacingOccurrences(of: "old", with: "new"))?.items.first?.after == "new")
}

@Test func lockHighlightsIntegrityDriftOnlyWhenVersionStaysTheSame() throws {
    let before = """
        packages:
          helper@1.0.0:
            resolution: {integrity: sha512-AAA}
          other@1.0.0:
            resolution: {integrity: sha512-BBB}
        """
    let after = """
        packages:
          helper@1.0.0:
            resolution:
              integrity: sha512-CCC
          other@1.1.0:
            resolution: {tarball: sample.tgz, integrity: sha512-DDD}
        """
    let report = try #require(lockChanges(before, after))
    #expect(!report.partial && report.items.count == 2)
    let integrity = try #require(report.items.first { $0.title == "helper" })
    #expect(integrity.action == .changed && integrity.level == .critical)
    #expect(integrity.detail.contains("Integrity") && integrity.detail.contains("1.0.0"))
    #expect(integrity.before == "sha512-AAA" && integrity.after == "sha512-CCC")
    #expect(integrity.location?.line == 4)
    let same = after.replacingOccurrences(of: "sha512-CCC", with: "sha512-AAA")
    #expect(lockChanges(before, same)?.items.map(\.action) == [.upgraded])
}

@Test func lockMarksConflictingMetadataAsPartial() throws {
    let previous = """
        dependencies:
          other: 2.0.0
        packages:
          /lib@1.0.0(peer@2.0.0):
            resolution: {integrity: sha512-A}
          /lib@1.0.0(peer@3.0.0):
            resolution: {integrity: sha512-A}
        """
    let current = previous.replacingOccurrences(of: "other: 2.0.0", with: "other: 2.0.1")
        .replacingOccurrences(
            of: "peer@2.0.0):\n    resolution: {integrity: sha512-A}",
            with: "peer@2.0.0):\n    resolution: {integrity: sha512-B}")
    let report = try #require(lockChanges(previous, current))
    #expect(report.partial)
    #expect(report.items.contains { $0.action == .upgraded })
}
