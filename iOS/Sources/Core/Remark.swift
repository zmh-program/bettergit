// What the reader makes of a pull request. It is a note to themselves, and nothing else follows from it. The app for the
// Mac has the same ones under the same names.
enum Remark: String, CaseIterable, Identifiable, Sendable {
    case empty, reviewed, doubted, important, later, skipped

    var id: Self { self }
    var title: String { rawValue.capitalized }
}
