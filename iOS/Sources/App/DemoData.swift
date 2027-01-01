#if DEBUG
    import Foundation

    enum DemoData {
        static let people = [
            "sam-rivera", "noor-h", "leo-tanaka", "mia-okafor", "jonas-weber", "renovate-bot", "priya-nair",
        ]
        static let owners = ["lumen", "harborworks", "fieldnotes", "openmeadow"]

        // Counted from the first launch, so a later one shows the same again.
        private static let now = UserDefaults(suiteName: "demo")?.object(forKey: "started") as? Date ?? .now

        static func picture(_ name: String) -> URL { URL(string: "https://demo.invalid/\(name).png")! }

        // MARK: Lists

        static let main = pull(
            "lumen/atlas-ios", 482, "Keep the scroll position when a thread collapses", "noor-h", hours: 0.4,
            checks: .passing, decision: .changesRequested, comments: 9, additions: 51, deletions: 15)

        static let requested = [
            main,
            pull(
                "lumen/gateway", 1207, "Retry idempotent requests with `backoff.WithJitter()`", "leo-tanaka", hours: 3,
                checks: .pending, comments: 2, additions: 96, deletions: 12),
        ]
        static let authored = [
            pull(
                "lumen/atlas-ios", 479, "Read the `ETag` before decoding the feed", "sam-rivera", hours: 5,
                checks: .passing, decision: .approved, comments: 4, additions: 41, deletions: 19),
            pull(
                "fieldnotes/markdown-kit", 88, "Parse footnotes inside of tables", "sam-rivera", .draft, hours: 22,
                checks: .failing, additions: 1_204, deletions: 310),
        ]
        static let large = pull(
            "lumen/gateway", 1201, "Shard the rate limiter by tenant", "priya-nair", hours: 47, checks: .failing,
            decision: .changesRequested, comments: 112, additions: 296, deletions: 148)
        static let open = [
            pull(
                "harborworks/tide", 61, "Bump the Swift toolchain to 6.2 and drop the last `@preconcurrency` imports",
                "renovate-bot", hours: 9, checks: .passing, additions: 48, deletions: 18),
            large,
            pull(
                "lumen/atlas-ios", 471, "Draw the timeline ruler without `Canvas`", "mia-okafor", hours: 70,
                comments: 1, additions: 133, deletions: 208),
        ]
        static let closed = [
            pull(
                "lumen/atlas-ios", 476, "Load avatars at the size they are shown", "sam-rivera", .merged, hours: 30,
                checks: .passing, decision: .approved, comments: 6, additions: 57, deletions: 22),
            pull(
                "harborworks/tide", 58, "Try a custom allocator for the tide tables", "jonas-weber", .closed,
                hours: 52, comments: 12, additions: 640, deletions: 15),
        ]
        static let older = (0..<16).map { index in
            pull(
                index.isMultiple(of: 3) ? "lumen/gateway" : "lumen/atlas-ios", 470 - index * 3,
                [
                    "Name the queue that decodes images", "Move the feed cursor into the store",
                    "Remove the second launch screen", "Test the empty Inbox on a small phone",
                    "Warn before a draft is discarded", "Cache the parsed descriptions",
                ][index % 6], people[1 + index % 5], index.isMultiple(of: 5) ? .closed : .merged,
                hours: 80 + Double(index) * 31, checks: .passing, comments: index % 4, additions: 40 + index * 7,
                deletions: 15 + index * 3)
        }

        static let pulls = requested + authored + open + closed + older
        static let feed = Feed(
            requested: requested, authored: authored, projects: open, closedAuthored: [closed[0]],
            closedProjects: closed)
        static let read = [479, 1201, 471, 476, 58]

        static let repositories =
            [
                ("lumen/atlas-ios", true), ("lumen/gateway", true), ("sam-rivera/dotfiles", false),
                ("fieldnotes/markdown-kit", false), ("harborworks/tide", false), ("lumen/design-tokens", true),
                ("lumen/atlas-android", true), ("sam-rivera/bookshelf", false), ("lumen/infrastructure", true),
                ("fieldnotes/website", false), ("sam-rivera/sourdough-timer", false), ("lumen/handbook", true),
                ("harborworks/charts", false), ("lumen/release-scripts", true), ("sam-rivera/advent", false),
                ("fieldnotes/fixtures", false),
            ].map { Repository(project: Project($0.0)!, isPrivate: $0.1) }
        static let others = ["openmeadow/tide-pool", "openmeadow/atlas", "openmeadow/markdown-kit"]
            .map { Repository(project: Project($0)!) }

        private static func pull(
            _ slug: String, _ number: Int, _ title: String, _ author: String, _ state: PullState = .open,
            hours: Double, checks: Checks? = nil, decision: Decision? = nil, comments: Int = 0, additions: Int,
            deletions: Int
        ) -> Pull {
            let verdict: Verdict? =
                decision == .approved ? .approved : decision == .changesRequested ? .changesRequested : nil
            let name = "jonas-weber"
            return Pull(
                id: PullID(project: Project(slug)!, number: number), title: title, body: "", author: author,
                avatar: picture(author), state: state, updated: now - hours * 3_600,
                base: id("base\(number)"), head: id("head\(number)"), baseBranch: "main",
                headBranch:
                    "\(author)/\(title.lowercased().filter { $0.isLetter || $0 == " " }.replacing(" ", with: "-"))",
                additions: additions, deletions: deletions,
                fileCount: number == 482 ? 7 : number == 1_201 ? 148 : 4 + number % 3, commentCount: comments,
                checks: checks,
                decision: decision,
                reviewers: number == 482
                    ? [
                        Reviewer(name: name, avatar: picture(name), verdict: .approved),
                        Reviewer(name: "mia-okafor", avatar: picture("mia-okafor"), verdict: .changesRequested),
                    ] : verdict.map { [Reviewer(name: name, avatar: picture(name), verdict: $0)] },
                commitCount: number == 482 ? 4 : 2)
        }

        static func copy(
            _ pull: Pull, body: String? = nil, updated: Date? = nil, head: String? = nil, files: [ChangedFile]? = nil
        ) -> Pull {
            Pull(
                id: pull.id, title: pull.title, body: body ?? pull.body, author: pull.author, avatar: pull.avatar,
                state: pull.state, updated: updated ?? pull.updated, base: pull.base, head: head ?? pull.head,
                baseBranch: pull.baseBranch, headBranch: pull.headBranch,
                additions: files?.reduce(0) { $0 + $1.additions } ?? pull.additions,
                deletions: files?.reduce(0) { $0 + $1.deletions } ?? pull.deletions,
                fileCount: files?.count ?? pull.fileCount, commentCount: nil, checks: pull.checks,
                commitCount: series(pull.id).count)
        }

        static func plain(_ pull: Pull) -> Pull {
            var pull = copy(pull)
            (pull.additions, pull.deletions, pull.fileCount) = (nil, nil, nil)
            (pull.checks, pull.decision, pull.reviewers, pull.commitCount) = (nil, nil, nil, nil)
            return pull
        }

        // MARK: One pull request

        // What it solves, as somebody has told it.
        static func issue(_ id: PullID) -> Edition? {
            guard id == PullID(project: main.id.project, number: 311) else { return nil }
            let said = [
                talk(
                    "discussion", 31_101, "noor-h", hours: 170,
                    "I can see it as well. `onGeometryChange` runs once for each row that disappears, and every one of them moves the page a little."
                ),
                talk(
                    "discussion", 31_102, "mia-okafor", hours: 168,
                    "Then it has to be a place in the text and not a number of points. @noor-h, do you want to try that?"
                ),
                talk("discussion", 31_103, "noor-h", hours: 167, "On it, see #482."),
            ]
            let issue = Pull(
                id: id, title: "The feed jumps to the top when a long thread is collapsed",
                body: """
                    ### What happens

                    1. Open a thread with more than 50 replies
                    2. Scroll to the middle
                    3. Collapse one of its branches

                    The feed goes back to the first post, and there is no way to find the place again.

                    ### What should happen

                    The line that was being read stays where it is. This used to work in 4.1, so it probably came with \
                    `ThreadLayout`.

                    > Seen on an iPhone 17 with iOS 26.5, and on an iPhone SE with the largest text.
                    """, author: "leo-tanaka", avatar: picture("leo-tanaka"), state: .open, updated: now - 167 * 3_600,
                base: "", head: "", baseBranch: "", headBranch: "", issue: .open)
            return Edition(
                pull: issue, changes: Batch(items: [], warnings: []), comments: Batch(items: said, warnings: []))
        }

        static let description = """
            Collapsing a long thread used to throw the reader back to the top of the feed, because the offset was \
            kept as a number of points and not as a place in the text. Fixes #311.

            `ScrollAnchor` now names the **line at the top** and how far it is from the edge. Restoring it takes one \
            layout pass.

            - [x] Threads that collapse above the reader
            - [x] A change of the text size
            - [ ] Rotation, which needs its own pull request

            ```swift
            let anchor = ScrollAnchor(in: layout, at: offset)
            thread.collapse()
            offset = anchor.restore(in: layout)
            ```

            ### How to test

            Open a thread with more than 50 replies, scroll to the middle and collapse one of its branches. The line \
            under your finger should not move.
            """

        private static let threadBefore = """
            import Observation
            import SwiftUI

            /// A thread with everything that was said in it.
            struct ThreadView: View {
                let thread: Thread
                @State private var offset: CGFloat = 0
                @State private var collapsed: Set<Reply.ID> = []
                @Environment(\\.dynamicTypeSize) private var textSize

                var body: some View {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(thread.replies) { reply in
                                ReplyRow(reply: reply, isCollapsed: collapsed.contains(reply.id)) {
                                    toggle(reply)
                                }
                            }
                        }
                        .padding(.horizontal)
                    }
                    .scrollPosition(offset: $offset)
                }

                private func toggle(_ reply: Reply) {
                    collapsed.formSymmetricDifference([reply.id])
                    offset = LegacyOffset.adjusted(offset, for: reply, isCollapsed: collapsed.contains(reply.id))
                }

                private var unread: [Reply] {
                    thread.replies.filter { !$0.isRead }
                }

                private func markAsRead(_ replies: [Reply]) async {
                    for reply in replies {
                        await thread.store.markAsRead(reply)
                    }
                }
            }

            #Preview {
                ThreadView(thread: .sample)
            }

            """

        private static let threadAfter = """
            import Observation
            import SwiftUI

            /// A thread with everything that was said in it.
            struct ThreadView: View {
                let thread: Thread
                @State private var offset: CGFloat = 0
                @State private var layout = ThreadLayout()
                @State private var collapsed: Set<Reply.ID> = []
                @Environment(\\.dynamicTypeSize) private var textSize

                var body: some View {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(thread.replies) { reply in
                                ReplyRow(reply: reply, isCollapsed: collapsed.contains(reply.id)) {
                                    toggle(reply)
                                }
                                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .scrollView) }) { layout[reply.id] = $0 }
                            }
                        }
                        .padding(.horizontal)
                    }
                    .scrollPosition(offset: $offset)
                    .onChange(of: textSize) { restore(ScrollAnchor(in: layout, at: offset)) }
                }

                private func toggle(_ reply: Reply) {
                    let anchor = ScrollAnchor(in: layout, at: offset)
                    collapsed.formSymmetricDifference([reply.id])
                    restore(anchor)
                }

                private func restore(_ anchor: ScrollAnchor?) {
                    guard let anchor else { return }
                    offset = anchor.restore(in: layout)
                }

                private var unread: [Reply] {
                    thread.replies.filter { !$0.isRead }
                }

                private func markAsRead(_ replies: [Reply]) async {
                    await withTaskGroup { group in
                        for reply in replies {
                            group.addTask { await thread.store.markAsRead(reply) }
                        }
                    }
                }
            }

            #Preview {
                ThreadView(thread: .sample)
            }

            """

        private static let anchor = """
            import CoreGraphics

            /// The line at the top of the page, and how far it is from the edge.
            struct ScrollAnchor: Equatable {
                let reply: Reply.ID
                let distance: CGFloat

                init?(in layout: ThreadLayout, at offset: CGFloat) {
                    guard let first = layout.first(below: offset) else { return nil }
                    reply = first.id
                    distance = first.frame.minY - offset
                }

                func restore(in layout: ThreadLayout) -> CGFloat {
                    guard let frame = layout[reply] else { return 0 }
                    return frame.minY - distance
                }
            }

            """

        private static let legacy = """
            import CoreGraphics

            enum LegacyOffset {
                static func adjusted(_ offset: CGFloat, for reply: Reply, isCollapsed: Bool) -> CGFloat {
                    // Guesses the height of a row from the number of its characters.
                    let height = CGFloat(reply.text.count) / 38 * 20
                    return isCollapsed ? offset - height : offset + height
                }
            }

            """

        private static let test = """
            import Testing

            @testable import Feed

            @Suite struct ScrollAnchorTests {
                @Test func aLineKeepsItsPlaceWhenAThreadAboveItCollapses() throws {
                    var layout = ThreadLayout.sample(rows: 50, height: 80)
                    let anchor = try #require(ScrollAnchor(in: layout, at: 1_640))
                    layout.collapse(3)
                    #expect(anchor.restore(in: layout) == 1_600)
                }

                @Test func anEmptyThreadHasNoAnchor() {
                    #expect(ScrollAnchor(in: ThreadLayout(), at: 0) == nil)
                }
            }

            """

        private static let guideBefore = """
            # Scrolling

            The feed keeps its offset in points. Rows above the reader can change their height, and `LegacyOffset`
            corrects the offset afterwards.

            """

        private static let guideAfter = """
            # Scrolling

            The feed keeps the line at the top of the page. Rows above the reader can change their height without
            moving it. See `ScrollAnchor`.

            """

        private static let sample = """
            {"id":"feed","replies":[\((1...60).map { "{\"id\":\($0),\"author\":\"reader-\($0)\",\"text\":\"A reply that is long enough to wrap\"}" }.joined(separator: ","))]}

            """

        private struct Change {
            let path: String
            var previous: String?
            let status: FileStatus
            let old, new: String
        }

        private static let changes = [
            Change(path: "Sources/Feed/ThreadView.swift", status: .modified, old: threadBefore, new: threadAfter),
            Change(path: "Sources/Feed/ScrollAnchor.swift", status: .added, old: "", new: anchor),
            Change(path: "Sources/Feed/LegacyOffset.swift", status: .removed, old: legacy, new: ""),
            Change(
                path: "Sources/Feed/Samples/long-thread.json", status: .modified, old: "{\"id\":\"feed\"}\n",
                new: sample),
            Change(
                path: "Sources/Feed/ThreadLayout.swift", previous: "Sources/Feed/RowLayout.swift", status: .renamed,
                old: "", new: ""),
            Change(path: "Tests/FeedTests/ScrollAnchorTests.swift", status: .added, old: "", new: test),
            Change(path: "docs/scrolling.md", status: .modified, old: guideBefore, new: guideAfter),
        ]

        // What is in the files once the change is in.
        static let written = Dictionary(
            uniqueKeysWithValues: changes.filter { $0.status != .removed }.map { ($0.path, $0.new) })

        static let sources = Dictionary(
            uniqueKeysWithValues: changes.map { (sha($0.path), $0.status == .removed ? $0.old : $0.new) })

        private static func sha(_ path: String) -> String {
            String(path.utf8.map { String(format: "%02x", $0) }.joined().suffix(40))
        }

        static func files(_ id: PullID) -> [ChangedFile] {
            if id == large.id { return shards }
            let shown = id == main.id ? changes : Array(changes.dropFirst(1).prefix(2 + id.number % 3))
            let files = shown.map { change in
                let (patch, additions, deletions) = patch(change.old, change.new)
                return ChangedFile(
                    path: change.path, previousPath: change.previous, sha: sha(change.path), status: change.status,
                    additions: additions, deletions: deletions, patch: change.previous == nil ? patch : nil)
            }
            guard id != main.id, let pull = pulls.first(where: { $0.id == id }) else { return files }
            // The rest of what the lists count is in a file that is too large to show.
            let additions = (pull.additions ?? 0) - files.reduce(0) { $0 + $1.additions }
            let deletions = (pull.deletions ?? 0) - files.reduce(0) { $0 + $1.deletions }
            return files + [
                ChangedFile(
                    path: timeline, previousPath: nil, sha: Self.id(timeline), status: .added, additions: 0,
                    deletions: 0,
                    patch: nil),
                ChangedFile(
                    path: "Tests/Fixtures/Feed.json", previousPath: nil, sha: sha("Feed.json"), status: .modified,
                    additions: max(additions, 0), deletions: max(deletions, 0), patch: nil),
            ]
        }

        // The change between two texts as Git writes it, with three lines around each place.
        private static func patch(_ old: String, _ new: String) -> (String, Int, Int) {
            func lines(_ text: String) -> [Substring] {
                text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
            }
            let (before, after) = (lines(old), lines(new))
            var (removed, added) = (Set<Int>(), Set<Int>())
            for change in after.difference(from: before) {
                switch change {
                case .remove(let offset, _, _): removed.insert(offset)
                case .insert(let offset, _, _): added.insert(offset)
                }
            }
            var rows: [(mark: String, text: Substring, old: Int, new: Int)] = []
            var (left, right) = (0, 0)
            while left < before.count || right < after.count {
                if removed.contains(left) {
                    rows.append(("-", before[left], left, right))
                    left += 1
                } else if added.contains(right) {
                    rows.append(("+", after[right], left, right))
                    right += 1
                } else {
                    rows.append((" ", before[left], left, right))
                    (left, right) = (left + 1, right + 1)
                }
            }
            let near = rows.indices.filter { index in
                rows[max(index - 3, 0)...min(index + 3, rows.count - 1)].contains { $0.mark != " " }
            }
            var result: [String] = []
            var start = near.startIndex
            while start < near.endIndex {
                var end = start
                while end + 1 < near.endIndex, near[end + 1] == near[end] + 1 { end += 1 }
                let hunk = rows[near[start]...near[end]]
                let (olds, news) = (hunk.count { $0.mark != "+" }, hunk.count { $0.mark != "-" })
                let scope = rows[..<near[start]].last { $0.text.contains("func ") || $0.text.contains("struct ") }?.text
                result.append(
                    "@@ -\(olds == 0 ? 0 : hunk.first!.old + 1),\(olds) +\(news == 0 ? 0 : hunk.first!.new + 1),\(news) @@"
                        + (scope.map { " " + $0.trimmingCharacters(in: .whitespaces) } ?? ""))
                result += hunk.map { $0.mark + $0.text }
                start = end + 1
            }
            return (result.joined(separator: "\n"), added.count, removed.count)
        }

        // MARK: What is said about it

        private static func line(_ text: String, in source: String = threadAfter) -> Int {
            (source.split(separator: "\n", omittingEmptySubsequences: false).firstIndex { $0.contains(text) } ?? 0) + 1
        }

        private static let shards = (1...148).map { index in
            ChangedFile(
                path: "internal/limiter/shard_\(index).go", previousPath: nil, sha: "shard\(index)",
                status: .modified, additions: 2, deletions: 1,
                patch: """
                    @@ -10,4 +10,5 @@ func (l *Limiter) allow(key string) bool {
                     \tl.mu.Lock()
                     \tdefer l.mu.Unlock()
                    -\treturn l.take(key)
                    +\tshard := l.shard(key, \(index))
                    +\treturn shard.take(key)
                     }
                    """)
        }

        static func comments(_ id: PullID) -> [ReviewComment] {
            if id == main.id { return comments }
            guard id == large.id else { return smallTalk(id) }
            return shards.prefix(112).enumerated().map { index, file in
                note(
                    1_000 + index, people[1 + index % 4], hours: 40 - Double(index) / 4,
                    "Does shard \(index + 1) need its own lock?", file.path, 13)
            }
        }

        private static func smallTalk(_ id: PullID) -> [ReviewComment] {
            guard let pull = pulls.first(where: { $0.id == id }) else { return [] }
            let hours = now.timeIntervalSince(pull.updated) / 3_600
            let lines = [
                "Thanks, this reads much better now.", "Can you add a line about this to the release notes?",
                "I tried it on an older phone and it holds up.", "Rebased, there was a conflict in the fixtures.",
            ]
            let verdict: Verdict? =
                pull.decision == .approved ? .approved : pull.decision == .changesRequested ? .changesRequested : nil
            let said = (0..<(pull.commentCount ?? 0)).map { index in
                talk(
                    "discussion", id.number * 100 + index, people[1 + index % 4], hours: hours + Double(index) * 3,
                    lines[index % lines.count])
            }
            return said.reversed()
                + (verdict.map { [talk("review", id.number, "jonas-weber", hours: hours + 1, "", $0)] } ?? [])
        }

        private static let comments: [ReviewComment] = [
            note(
                1, "mia-okafor", hours: 50, "Could this be `nil` instead? Going to the top looks like a jump.",
                "Sources/Feed/ScrollAnchor.swift", line("else { return 0 }", in: anchor)),
            note(
                2, "noor-h", hours: 48,
                "The row is only gone when the thread was deleted, and then the page is empty as well. I’d rather keep the call site simple.",
                "Sources/Feed/ScrollAnchor.swift", line("else { return 0 }", in: anchor), replyTo: 1),
            note(
                3, "jonas-weber", hours: 31,
                """
                `formSymmetricDifference` reads oddly for a toggle. What about this?

                ```suggestion
                    if collapsed.remove(reply.id) == nil { collapsed.insert(reply.id) }
                ```
                """, "Sources/Feed/ThreadView.swift", line("formSymmetricDifference")),
            note(
                4, "mia-okafor", hours: 1.2,
                "This writes to `layout` for every row on every frame while scrolling. Did you measure it with a long thread? An `@Observable` store that is only read when a thread collapses would not invalidate the body.",
                "Sources/Feed/ThreadView.swift", line("onGeometryChange")),
            note(
                5, "noor-h", hours: 0.5, "Good catch, it dropped frames above 200 rows. Moving it into the store.",
                "Sources/Feed/ThreadView.swift", line("onGeometryChange"), replyTo: 4),
            note(
                6, "leo-tanaka", hours: 53, "Is this still needed after the change below?",
                "Sources/Feed/ThreadView.swift", nil),
            talk("review", 7, "jonas-weber", hours: 30, "", .approved),
            talk(
                "review", 8, "mia-okafor", hours: 1.1,
                "Nearly there. The anchor itself is a big improvement, I only worry about the writes while scrolling.",
                .changesRequested),
            talk(
                "discussion", 9, "sam-rivera", hours: 28,
                "I tried it on an iPhone SE with the largest text. The line stays where it is, even with a keyboard open."
            ),
            talk("discussion", 10, "noor-h", hours: 27, "Thank you! That was the case I could not test."),
        ]

        private static func note(
            _ id: Int, _ author: String, hours: Double, _ body: String, _ path: String, _ line: Int?,
            replyTo: Int? = nil
        ) -> ReviewComment {
            ReviewComment(
                id: "inline-\(id)", author: author, avatar: picture(author),
                date: now - hours * 3_600, body: body, path: path, line: line, startLine: nil,
                isLeft: false, replyTo: replyTo.map { "inline-\($0)" }, outdated: line == nil, url: main.id.url)
        }

        private static func talk(
            _ kind: String, _ id: Int, _ author: String, hours: Double, _ body: String, _ verdict: Verdict? = nil
        ) -> ReviewComment {
            ReviewComment(
                id: "\(kind)-\(id)", author: author, avatar: picture(author),
                date: now - hours * 3_600, body: body, path: nil, line: nil, startLine: nil,
                isLeft: false, replyTo: nil, outdated: false, url: main.id.url, verdict: verdict)
        }
    }
#endif
