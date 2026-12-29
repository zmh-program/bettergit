import Foundation
import Testing

@testable import BetterGitCore

@Suite struct SemanticStringsTests {
    @Test func matchesOnlyLanguageSiblingsOfTheSameCatalog() {
        let path = "web/locales/en/auth.json"
        let candidates = [
            "web/locales/en/feed.json", "web/locales/zh-Hant/auth.json", path, "web/locales/mocks/auth.json",
            "web/locales/fr/auth.json", "app/locales/de/auth.json", "web/locales/pt_BR/pages/auth.json",
        ]
        #expect(
            SemanticStrings.peers(for: path, among: candidates) == [
                "web/locales/fr/auth.json", "web/locales/zh-Hant/auth.json",
            ])
        #expect(
            SemanticStrings.peers(for: "i18n/en.json", among: ["i18n/zh_CN.json", "web/en.json"]) == [
                "i18n/zh_CN.json"
            ])
        #expect(SemanticStrings.supports("web/messages.fr-CA.json"))
        #expect(SemanticStrings.supports("assets/_locales/en/messages.json"))
        #expect(!SemanticStrings.supports("package.json"))
        #expect(!SemanticStrings.supports("test/snapshots/feature.json"))
        #expect(!SemanticStrings.supports("values-night/strings.xml"))
    }

    @Test func nestedJSONTracksRealEditsAcrossSiblingsAndIgnoresOldGaps() throws {
        let path = "i18n/en.json"
        let old = #"{"old":"gap", "auth":{"ok":"Go","cancel":"Stop"}}"#
        let new = """
            {
                "auth": {
                    "ok": "Confirm",
                    "retry": "Try again"
                },
                "old": "gap"
            }
            """
        let fr = #"{"auth":{"ok":"Oui","retry":"Recommencer"}}"#
        let de = #"{"auth":{"ok":"Ja"}}"#
        let report = try #require(
            SemanticStrings.analyze(
                SemanticInput(
                    path, before: old, after: new,
                    peers: [
                        SemanticPeer("i18n/fr.json", before: fr, after: fr),
                        SemanticPeer("i18n/de.json", before: de, after: de),
                        SemanticPeer("other/zh.json", after: "{}"),
                    ])))
        #expect(report.kind == .translations)
        #expect(!report.partial)
        #expect(report.items.count == 3)
        let gap = try #require(report.items.first { $0.title == "auth.retry" })
        #expect(gap.action == .missing && gap.level == .attention)
        #expect(gap.after == "Try again")
        #expect(gap.detail.contains("de"))
        #expect(!gap.detail.contains("zh"))
        #expect(gap.location == SemanticLocation(path, .right, 4))
        let edited = try #require(report.items.first { $0.title == "auth.ok" })
        #expect(edited.before == "Go" && edited.after == "Confirm")
        #expect(edited.location == SemanticLocation(path, .right, 3))
        #expect(edited.action == .changed)
        let removed = try #require(report.items.first { $0.title == "auth.cancel" })
        #expect(removed.action == .removed)
        #expect(removed.location == SemanticLocation(path, .left, 1))
    }

    @Test func malformedOrDeletedPeersAreNotEvidenceOfMissingTranslations() throws {
        let report = try #require(
            SemanticStrings.analyze(
                SemanticInput(
                    "messages/en.json", after: #"{"a":"a"}"#,
                    peers: [
                        SemanticPeer("messages/fr.json", after: "{"), SemanticPeer("messages/de.json", before: "{}"),
                    ]
                )))
        #expect(report.partial)
        #expect(report.items.first?.action == .added)
        for bad in ["{", #"{"a":"A","a":"B"}"#, #"{"a":broken}"#] {
            #expect(SemanticStrings.analyze(SemanticInput("en.json", before: #"{"a":"Hi"}"#, after: bad)) == nil)
        }
    }

    @Test func arbIgnoresMetadataAndResolvesEscapes() throws {
        let report = try #require(
            SemanticStrings.analyze(
                SemanticInput(
                    "lib/l10n/app_en.arb",
                    after: #"{"@@locale":"en","@title":{"description":"Note"},"title":"Open\nfile"}"#,
                    peers: [SemanticPeer("lib/l10n/app_es.arb", after: #"{"title":" "}"#)]
                )))
        #expect(report.items.count == 1)
        #expect(report.items[0].title == "title")
        #expect(report.items[0].after == "Open\nfile")
        #expect(report.items[0].action == .missing)
    }

    @Test func appleStringsCommentsEscapesAndDeletedCopy() throws {
        let old = #"""
            /* "ignored" = "No"; */
            // "ignored" = "No";
            "cancel" = "Cancel";
            "save" = "Save \"as\"";
            """#
        let path = "en.lproj/Localizable.strings"
        let report = try #require(
            SemanticStrings.analyze(
                SemanticInput(
                    path, before: old, after: #""save" = "Save \"as\"";"#,
                    peers: [SemanticPeer("fr.lproj/Localizable.strings", after: #""cancel" = "Annuler";"#)]
                )))
        #expect(report.items.count == 1)
        let item = try #require(report.items.first)
        #expect(item.title == "cancel" && item.action == .missing)
        #expect(item.location == SemanticLocation(path, .left, 3))
        #expect(item.related == [SemanticLocation("fr.lproj/Localizable.strings", .right, 1)])
    }

    @Test func stringCatalogUsesTheSourceLanguageAndRespectsOptOuts() throws {
        let catalog = """
            {"sourceLanguage":"en","strings":{
              "Save":{"localizations":{"fr":{"stringUnit":{"state":"translated","value":"Enregistrer"}}}},
              "Cancel":{},
              "Brand":{"shouldTranslate":false},
              "Done":{"localizations":{"fr":{"stringUnit":{"state":"new","value":"Done"}}}}
            }}
            """
        let report = try #require(SemanticStrings.analyze(SemanticInput("Localizable.xcstrings", after: catalog)))
        let gaps = report.items.filter { $0.action == .missing }
        #expect(gaps.map(\.title).sorted() == ["Cancel", "Done"])
        #expect(gaps.allSatisfy { $0.detail.contains("fr") })
        #expect(report.items.contains { $0.title == "Save" && $0.after == "Enregistrer" && $0.location?.line == 2 })
    }

    @Test func androidResourcesIncludeOnlyApplicableLocales() throws {
        let path = "app/src/main/res/values/strings.xml"
        let fr = "app/src/main/res/values-fr/strings.xml"
        let old = #"<resources><string name="title">A &amp; B</string></resources>"#
        let new = #"""
            <resources>
              <string name="title">A &amp; B</string>
              <string name="copy">Copy</string>
              <string name="brand" translatable="false">Brand</string>
            </resources>
            """#
        let report = try #require(
            SemanticStrings.analyze(
                SemanticInput(
                    path, before: old, after: new, peers: [SemanticPeer(fr, after: old)]
                )))
        let gap = try #require(report.items.first { $0.action == .missing })
        #expect(gap.title == "copy" && gap.detail.contains("fr"))
        #expect(gap.location == SemanticLocation(path, .right, 3))
        #expect(report.items.filter { $0.action == .missing }.count == 1)
        #expect(!report.items.contains { $0.title == "title" })
        #expect(SemanticStrings.analyze(SemanticInput(path, after: "<!DOCTYPE a><resources/>")) == nil)
    }

    @Test func newLanguageShowsAbsentKeysButDeletedLanguageOnlyReportsRemovals() throws {
        let path = "locales/de/messages.json"
        let peer = SemanticPeer("locales/en/messages.json", after: #"{"save":"Save","cancel":"Cancel"}"#)
        let text = #"{"save":"Save"}"#
        let added = try #require(SemanticStrings.analyze(SemanticInput(path, after: text, peers: [peer])))
        let missing = try #require(added.items.first { $0.title == "cancel" })
        #expect(missing.action == .missing && missing.location == nil)
        #expect(missing.related == [SemanticLocation(peer.path, .right, 1)])
        let deleted = try #require(SemanticStrings.analyze(SemanticInput(path, before: text, peers: [peer])))
        #expect(deleted.items.map(\.action) == [.removed])
    }

    @Test func stringCatalogAnchorsRemovedAndRestoredPluralForms() throws {
        let path = "Localizable.xcstrings"
        let both = """
            {"sourceLanguage":"en","strings":{"messages":{"localizations":{"fr":{"variations":{"plural":{
              "one":{"stringUnit":{"value":"One message"}},
              "other":{"stringUnit":{"value":"Many messages"}}
            }}}}}}}
            """
        let single = """
            {"sourceLanguage":"en","strings":{"messages":{"localizations":{"fr":{"variations":{"plural":{
              "one":{"stringUnit":{"value":"One message"}}
            }}}}}}}
            """
        let removed = try #require(SemanticStrings.analyze(SemanticInput(path, before: both, after: single)))
        let restored = try #require(SemanticStrings.analyze(SemanticInput(path, before: single, after: both)))
        #expect(removed.items.map(\.location) == [SemanticLocation(path, .left, 3)])
        #expect(restored.items.map(\.location) == [SemanticLocation(path, .right, 3)])
    }

    @Test func stringCatalogAnchorsChangedGrammaticalForms() throws {
        let old = """
            {"sourceLanguage":"en","strings":{
              "messages":{"localizations":{
                "en":{"variations":{"plural":{
                  "one":{"stringUnit":{"value":"One message"}},
                  "other":{"stringUnit":{"value":"Many messages"}}
                }}},
                "ja":{"stringUnit":{"state":"translated","value":"Messages"}}
              }}
            }}
            """
        let path = "Localizable.xcstrings"
        let updated = old.replacingOccurrences(of: "Many messages", with: "More messages")
        let report = try #require(SemanticStrings.analyze(SemanticInput(path, before: old, after: updated)))
        let item = try #require(report.items.first)
        #expect(report.items.count == 1)
        #expect(item.title == "messages" && item.action == .changed)
        #expect(item.location == SemanticLocation(path, .right, 5))
        #expect(
            SemanticStrings.analyze(
                SemanticInput(
                    path, before: old,
                    after: #"{"sourceLanguage":"en","strings":null}"#)) == nil)
    }

    @Test func chromeIgnoresDescriptionsAndPlainJsonIgnoresWhitespaceAndOrder() {
        let messages = #"{"title":{"message":"Hello","description":"Greeting"}}"#
        #expect(
            SemanticStrings.analyze(
                SemanticInput(
                    "_locales/en/messages.json", before: messages,
                    after: messages.replacingOccurrences(of: "Greeting", with: "Intro"))) == nil)
        #expect(
            SemanticStrings.analyze(
                SemanticInput(
                    "en.json",
                    before: #"{"a":"A","b":"B"}"#, after: #"{ "b" : "B", "a":"\u0041" }"#)) == nil)
        #expect(!SemanticStrings.supports("packages/app/config.new.json"))
        #expect(SemanticStrings.supports("apps/locales/zh-CN.settings.json"))
    }

    @Test func multilingualBundleKeepsChangesWithTheSameKeyTogether() throws {
        let source = """
            {
                "en": {"page":{"title":"Home", "close":"Close"}},
                "fr": {"page":{"title":"Accueil"}}
            }
            """
        let report = try #require(SemanticStrings.analyze(SemanticInput("i18n.json", after: source)))
        #expect(report.items.map(\.title) == ["page.close", "page.title", "page.title"])
        #expect(report.items.map(\.action) == [.missing, .added, .added])
        #expect(report.items.last?.location?.line == 3)
        #expect(SemanticStrings.analyze(SemanticInput("i18n.json", after: #"{"version":3}"#)) == nil)
    }
}
