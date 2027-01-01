#if DEBUG
    import CryptoKit
    import UIKit

    // The files and the history behind the pull requests of the demo.
    extension DemoData {
        static func id(_ name: String) -> String {
            Insecure.SHA1.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        // MARK: Commits

        private static let titles = [
            "Keep the scroll position when a thread collapses", "Name the queue that decodes images",
            "Read the `ETag` before decoding the feed", "Move the feed cursor into the store",
            "Load avatars at the size they are shown", "Remove the second launch screen",
            "Test the empty Inbox on a small phone", "Warn before a draft is discarded",
            "Cache the parsed descriptions",
            "Draw the timeline ruler without `Canvas`", "Update the release notes for 4.2",
            "Let VoiceOver read the whole timeline as one element instead of one element per tick",
        ]

        // How much there is to read in one of them, which repeats after three.
        private static let sizes = (0..<3).map { index in
            let files = files(ofCommit: index)
            return (files.count, files.reduce(0) { $0 + $1.additions }, files.reduce(0) { $0 + $1.deletions })
        }

        private static func files(ofCommit index: Int) -> [ChangedFile] {
            let all = files(main.id)
            return (0..<(1 + index % 3)).map { all[($0 + index) % 3] }
        }

        static func commits(_ project: Project) -> [Commit] {
            (0..<64).map { index in
                // A few on the first day, and fewer the further back it goes.
                let hours = 1.5 + Double(index) * 2.7 + Double(index * index) * 0.35
                let number = 481 - index * 2
                let title = titles[(index + project.slug.count) % titles.count]
                let details =
                    index.isMultiple(of: 3)
                    ? "\n\nThe old one guessed the height of a row from the number of its characters, which was\nwrong for every script but one. Rows are measured now when they are laid out.\n\nReviewed-by: Mia Okafor"
                    : ""
                return commit(
                    project, "\(project.id) \(index)",
                    title + (index.isMultiple(of: 4) ? "" : " (#\(number))") + details,
                    people[1 + index % 6], hours: hours,
                    checks: index == 2 ? .failing : index == 0 ? .pending : .passing,
                    after: "\(project.id) \(index + 1)", size: sizes[index % 3])
            }
        }

        // The commits of a pull request, the oldest first.
        static func series(_ id: PullID) -> [Commit] {
            guard let pull = pulls.first(where: { $0.id == id }) else { return [] }
            let hours = -pull.updated.timeIntervalSinceNow / 3_600
            let steps =
                id == main.id
                ? [
                    "Add an anchor that names a line", "Measure the rows of a thread",
                    "Restore the anchor after a change",
                    "Move the layout into a store",
                ] : ["Try the smallest thing that works", "Handle what the first try left out"]
            return steps.enumerated().map { index, title in
                let isLast = index == steps.count - 1
                return commit(
                    id.project, isLast ? "head\(id.number)" : "\(id.id) \(index)", title, pull.author,
                    hours: hours + Double(steps.count - 1 - index) * 9, checks: isLast ? pull.checks : .passing)
            }
        }

        private static func commit(
            _ project: Project, _ name: String, _ message: String, _ author: String, hours: Double, checks: Checks?,
            after parent: String? = nil, size: (files: Int, additions: Int, deletions: Int)? = nil
        ) -> Commit {
            Commit(
                project: project, sha: id(name), message: message, author: author, name: author,
                avatar: picture(author), date: Date(timeIntervalSinceNow: -hours * 3_600),
                parents: [id(parent ?? "\(name) before")],
                additions: size?.additions, deletions: size?.deletions, fileCount: size?.files, checks: checks)
        }

        static func change(_ project: Project, _ sha: String) -> Change? {
            let known = commits(project) + pulls.filter { $0.id.project == project }.flatMap { series($0.id) }
            guard let index = known.firstIndex(where: { $0.sha.hasPrefix(sha) }) else { return nil }
            // GitHub leaves out what was checked and where it came from.
            var commit = known[index]
            (commit.checks, commit.fileCount, commit.number) = (nil, nil, nil)
            return Change(commits: [commit], count: 1, files: Batch(items: files(ofCommit: index), warnings: []))
        }

        static func comparison(_ project: Project, _ from: String, _ to: String) -> Change? {
            for pull in pulls where pull.head == to {
                let commits = series(pull.id)
                guard let index = commits.firstIndex(where: { $0.sha == from }) else { continue }
                let new = Array(commits[(index + 1)...].reversed())
                return Change(
                    commits: new, count: new.count, files: Batch(items: Array(files(pull.id).prefix(2)), warnings: []),
                    standing: .ahead)
            }
            let commits = commits(project)
            guard let end = commits.firstIndex(where: { $0.sha == from }) else { return nil }
            return Change(
                commits: Array(commits[..<end]), count: end,
                files: Batch(items: files(main.id).filter { $0.status != .renamed }, warnings: []), standing: .ahead)
        }

        // What was there before the last two commits of it.
        static let read482 = id("\(main.id.id) 1")

        // MARK: Files

        private static let readme = """
            # Atlas

            The feed of **Lumen** for iPhone. It keeps what was read, and opens where it was left.

            ![The timeline](docs/images/timeline.png)

            ## Getting started

            1. Install the toolchain with `mise install`
            2. Open `Atlas.xcodeproj`
            3. Run the `Atlas` scheme

            ```sh
            mise install
            xcodebuild -scheme Atlas test
            ```

            See [how scrolling works](docs/scrolling.md) and the [anchor](Sources/Feed/ScrollAnchor.swift). Problems with
            a long thread are collected in #482, and @mia-okafor knows the timeline best.

            ## Layout

            | Folder | What is in it |
            | --- | --- |
            | `Sources/Feed` | Threads, rows and where they are |
            | `Sources/Timeline` | The ruler and everything on it |
            | `Tests` | One target for each of them |

            ## Releasing

            Every merge into `main` is built. A tag makes a release, as described in [Getting started](#getting-started).
            """

        private static let plain: [String: String] = {
            var files = [
                "README.md": readme,
                "Package.swift": """
                // swift-tools-version: 6.2
                import PackageDescription

                let package = Package(
                    name: "Atlas",
                    platforms: [.iOS(.v26)],
                    products: [.library(name: "Feed", targets: ["Feed"])],
                    targets: [
                        .target(name: "Feed"),
                        .target(name: "Timeline", dependencies: ["Feed"]),
                        .testTarget(name: "FeedTests", dependencies: ["Feed"]),
                    ])

                """,
                ".gitignore": ".build\nDerivedData\n*.xcuserstate\n",
                ".github/workflows/ci.yml": """
                name: CI
                on: [push]
                jobs:
                  test:
                    runs-on: macos-26
                    steps:
                      - uses: actions/checkout@v6
                      - run: swift test

                """,
            ]
            for (folder, names) in [
                "Sources/Feed": ["FeedStore", "FeedView", "ReplyRow", "Thread", "ThreadStore"],
                "Sources/Feed/Media": ["AvatarLoader", "ImageCache", "ImageDecoder"],
                "Sources/Timeline": ["Ruler", "RulerTicks", "TimelineView", "TimelineZoom"],
                "Sources/App": ["AppDelegate", "AtlasApp", "Settings"],
                "Tests/FeedTests": ["FeedStoreTests", "ThreadTests"],
            ] {
                for (index, name) in names.enumerated() {
                    files["\(folder)/\(name).swift"] = store(name, with: names[(index + 1) % names.count])
                }
            }
            return files
        }()

        private static func store(_ name: String, with other: String) -> String {
            let verbs = ["load", "refresh", "insert", "remove", "move", "select", "restore", "save"]
            let methods = (name.count % 3 == 0 ? verbs : Array(verbs.prefix(4))).map { verb in
                """
                    /// Runs on the queue of the store, so the page never waits for it.
                    func \(verb)(_ items: [Item], animated: Bool = true) async throws {
                        guard !items.isEmpty, !isCancelled else { return }
                        let previous = self.items
                        do {
                            self.items = try await source.\(verb)(items)
                            logger.debug("\(verb) finished with \\(items.count) items")
                        } catch {
                            self.items = previous
                            throw error
                        }
                    }

                """
            }
            return """
                import Foundation
                import Observation

                @MainActor @Observable
                final class \(name) {
                    struct Item: Identifiable, Sendable {
                        let id: UUID
                        var title: String
                        var isRead = false
                    }

                    private(set) var items: [Item] = []
                    private var isCancelled = false
                    private let source: any Source
                    private let other: \(other)

                    init(source: any Source, other: \(other)) {
                        (self.source, self.other) = (source, other)
                    }

                \(methods.joined(separator: "\n"))
                }

                extension \(name) {
                    var unread: [Item] { items.filter { !$0.isRead } }
                }

                """
        }

        static let timeline = "docs/images/timeline.png"

        static let contents: [String: Data] = {
            var contents = plain.mapValues { Data($0.utf8) }
            for (path, text) in written { contents[path] = Data(text.utf8) }
            contents[timeline] = drawing
            return contents
        }()

        static func tree(_ project: Project) -> Tree {
            Tree(
                sha: commits(project)[0].sha,
                files: contents.sorted { $0.key < $1.key }.map { path, data in
                    Tree.File(path: path, sha: id(path), size: data.count)
                })
        }

        static func blob(_ sha: String) -> Data? {
            sources[sha].map { Data($0.utf8) } ?? contents.first { id($0.key) == sha }?.value
        }

        private static let drawing: Data = {
            let size = CGSize(width: 320, height: 180)
            return UIGraphicsImageRenderer(size: size).pngData { context in
                UIColor(white: 0.97, alpha: 1).setFill()
                context.fill(CGRect(origin: .zero, size: size))
                for index in 0..<16 {
                    let height = 30 + CGFloat(index * 37 % 90)
                    UIColor(hue: 0.58 + CGFloat(index) * 0.01, saturation: 0.6, brightness: 0.85, alpha: 1).setFill()
                    UIBezierPath(
                        roundedRect: CGRect(x: 16 + CGFloat(index) * 18, y: 150 - height, width: 11, height: height),
                        cornerRadius: 4
                    ).fill()
                }
            }
        }()

        // Whole words, as GitHub finds them.
        static func findings(_ text: String) -> [Finding] {
            guard let word = try? Regex("\\b\(NSRegularExpression.escapedPattern(for: text))\\b").ignoresCase() else {
                return []
            }
            return contents.sorted { $0.key < $1.key }.compactMap { path, data in
                let lines = String(decoding: data, as: UTF8.self).split(
                    separator: "\n", omittingEmptySubsequences: false)
                guard let index = lines.firstIndex(where: { $0.contains(word) }) else { return nil }
                let excerpt = lines[max(index - 1, 0)...min(index + 1, lines.count - 1)].joined(separator: "\n")
                return Finding(path: path, sha: id(path), excerpts: [excerpt])
            }
        }

        static func blame(_ path: String, _ project: Project) -> [Blame] {
            let lines = contents[path].map { String(decoding: $0, as: UTF8.self).split(separator: "\n").count } ?? 1
            let commits = commits(project)
            return stride(from: 1, through: max(lines * 2, 1), by: 9).enumerated().map { index, line in
                Blame(first: line, last: line + 8, commit: commits[(index * 5 + path.count) % commits.count])
            }
        }

        // MARK: Checks and people

        static func checks(_ sha: String) -> [Check] {
            let state = (pulls.first { $0.head == sha }?.checks) ?? .passing
            let names = [
                ("Build", "CI", 214), ("Unit Tests", "CI", 389), ("UI Tests", "CI", 1_022), ("Lint", "CI", 31),
                ("Snapshot Tests", "CI", 540), ("Deploy Preview", "Release", 0),
            ]
            return names.enumerated().map { index, item in
                let result: Check.Result =
                    index == 5
                    ? .skipped
                    : index == 1 && state == .failing ? .failed : index == 2 && state == .pending ? .running : .passed
                return Check(
                    id: item.0, name: item.0, group: item.1, result: result,
                    note: result == .failed ? "2 of 418 tests failed" : nil,
                    url: URL(string: "https://github.com/lumen"),
                    seconds: item.2)
            }
        }

        static func person(_ login: String) -> Person? {
            guard (people + owners).contains(login) else { return nil }
            let name = login.split(separator: "-").map(\.capitalized).joined(separator: " ")
            guard !owners.contains(login) else {
                return Person(
                    login: login, name: name, avatar: picture(login), bio: "Tools for people who read a lot.",
                    location: "Lisbon", followers: 1_204, repositories: 42, isOrganization: true)
            }
            return Person(
                login: login, name: name, avatar: picture(login), bio: "Layout, scrolling and everything in between.",
                company: "Lumen", location: "Rotterdam", followers: 318, repositories: 27)
        }

        static func work(_ login: String) -> Work {
            Work(
                authored: pulls.filter { $0.author == login && PullFilter.open.includes($0.state) },
                reviewed: pulls.filter { $0.author != login && $0.id.number % 3 == login.count % 3 }.prefix(5).map {
                    $0
                },
                repositories: Array(repositories.dropFirst(login.count % 5).prefix(4)))
        }
    }
#endif
