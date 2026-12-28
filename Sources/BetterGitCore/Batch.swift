import Foundation

extension LocalGit {
    @concurrent static func patches(_ set: ChangeSet, context: Int) async throws -> [String: Document] {
        let args = ["diff", "--raw", "--no-abbrev", "--numstat", "-z", "--patch", "-U\(context)"] + options
        let data = try await Command.git(set.directory, args + [set.base, set.head, "--"], cap: 12 * 1024 * 1024).data
        let invalid = ReaderError("The patch list changed during loading.")
        guard let split = data.range(of: Data([0, 0])),
            try parse(data.prefix(split.upperBound - 1)) == set.changes
        else { throw invalid }
        let marker = Data("\ndiff --git ".utf8)
        var start = split.upperBound
        var documents = [String: Document]()
        for change in set.changes {
            try Task.checkCancellation()
            guard start < data.endIndex, data[start...].starts(with: marker.dropFirst()) else { throw invalid }
            let end = data.range(of: marker, in: start..<data.endIndex).map { $0.lowerBound + 1 } ?? data.endIndex
            if !change.binary {
                let stop = min(end, start + Command.limit)
                documents[change.path] = Output(data: Data(data[start..<stop]), truncated: stop < end).document
            }
            start = end
        }
        guard start == data.endIndex else { throw invalid }
        return documents
    }
}

enum Batch {
    case counting(Int)
    case loading(Task<[String: Document]?, Never>)
    case finished
}

extension Reader {
    func prefetched(_ set: ChangeSet, key: String, path: String, context: Int) async throws -> Document? {
        try Task.checkCancellation()
        guard set.changes.count >= 16, context == 10000 else { return nil }
        if batches.count >= 12, batches[key] == nil {
            batches = batches.filter { if case .loading = $0.value { true } else { false } }
        }
        switch batches[key] ?? .counting(0) {
        case .finished: return nil
        case .counting(let count) where count < 8:
            batches[key] = .counting(count + 1)
            return nil
        case .loading(let task):
            let result = await task.value
            try Task.checkCancellation()
            return result?[path]
        case .counting:
            let task = Task(priority: .utility) { try? await LocalGit.patches(set, context: context) }
            batches[key] = .loading(task)
            let result = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            batches[key] = task.isCancelled ? nil : .finished
            if let result {
                for (file, doc) in result {
                    documents.setObject(
                        CachedDocument(doc), forKey: (key + file) as NSString, cost: doc.text.utf8.count + 256)
                }
            }
            try Task.checkCancellation()
            return result?[path]
        }
    }
}
