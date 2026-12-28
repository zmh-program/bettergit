import AppKit
import BetterGitCore
import PDFKit

// Draws the pages of two PDFs away from the interface. A document is only ever touched from here.
actor Press {
    private let old, new: PDFDocument?
    // Comparing how pages look takes a while, so a long document is compared by its words.
    private static let most = 80

    init(old: Data?, new: Data?) {
        self.old = old.flatMap(PDFDocument.init(data:))
        self.new = new.flatMap(PDFDocument.init(data:))
    }

    private func page(_ side: Side, _ index: Int) -> PDFPage? { (side == .left ? old : new)?.page(at: index) }

    func image(_ side: Side, _ index: Int, width: Int) -> CGImage? {
        guard let page = page(side, index) else { return nil }
        let size = Self.size(of: page)
        let height = Int((CGFloat(width) * size.height / size.width).rounded())
        return draw(
            page, width: width, height: height, space: CGColorSpace(name: CGColorSpace.sRGB),
            CGImageAlphaInfo.noneSkipLast)?
            .makeImage()
    }

    // Where the words that are looked for stand on a page, in shares of its size counted from the top left.
    func places(of query: String, _ side: Side, _ index: Int) -> [CGRect] {
        guard !query.isEmpty, let page = page(side, index), let text = page.string as NSString? else { return [] }
        let box = page.bounds(for: .cropBox)
        var found: [CGRect] = []
        var range = NSRange(location: 0, length: text.length)
        while found.count < 200 {
            let match = text.range(of: query, options: .caseInsensitive, range: range)
            guard match.location != NSNotFound else { break }
            for line in page.selection(for: match)?.selectionsByLine() ?? [] where page.rotation == 0 {
                let place = line.bounds(for: page)
                found.append(
                    CGRect(
                        x: (place.minX - box.minX) / box.width, y: (box.maxY - place.maxY) / box.height,
                        width: place.width / box.width, height: place.height / box.height))
            }
            range = NSRange(location: NSMaxRange(match), length: text.length - NSMaxRange(match))
        }
        return found
    }

    func texts(of spreads: [Booklet.Spread]) -> [String] {
        spreads.map { spread in
            (spread.new.flatMap { page(.right, $0) } ?? spread.old.flatMap { page(.left, $0) })?.string ?? ""
        }
    }

    func spreads() -> [Booklet.Spread] {
        guard let old, let new else {
            guard let only = new ?? old else { return [] }
            return (0..<only.pageCount).map { index in
                let size = only.page(at: index).map(Self.size) ?? .zero
                return Booklet.Spread(
                    old: new == nil ? index : nil, new: new == nil ? nil : index, oldSize: size, newSize: size,
                    isChanged: false)
            }
        }
        let looks = old.pageCount + new.pageCount <= Self.most
        let before = (0..<old.pageCount).map { mark(old.page(at: $0), looks: looks) }
        let after = (0..<new.pageCount).map { mark(new.page(at: $0), looks: looks) }
        var result: [Booklet.Spread] = []
        var (one, two) = (0, 0)
        func add(_ left: Int?, _ right: Int?, isChanged: Bool) {
            let sizes = (
                left.flatMap { old.page(at: $0) }.map(Self.size), right.flatMap { new.page(at: $0) }.map(Self.size)
            )
            var spread = Booklet.Spread(
                old: left, new: right, oldSize: sizes.0 ?? sizes.1 ?? .zero, newSize: sizes.1 ?? sizes.0 ?? .zero,
                isChanged: isChanged)
            if isChanged, let left, let right, let first = old.page(at: left), let second = new.page(at: right) {
                (spread.oldMarks, spread.newMarks) = differences(first, second)
            }
            result.append(spread)
        }
        func close(_ left: Int, _ right: Int) {
            while one < left || two < right {
                add(one < left ? one : nil, two < right ? two : nil, isChanged: true)
                (one, two) = (min(one + 1, left), min(two + 1, right))
            }
        }
        let steps = after.difference(from: before)
        var (gone, fresh) = (Set<Int>(), Set<Int>())
        for step in steps {
            switch step {
            case .remove(let offset, _, _): gone.insert(offset)
            case .insert(let offset, _, _): fresh.insert(offset)
            }
        }
        for (left, right) in zip(
            before.indices.filter { !gone.contains($0) }, after.indices.filter { !fresh.contains($0) })
        {
            close(left, right)
            add(left, right, isChanged: false)
            (one, two) = (left + 1, right + 1)
        }
        close(before.count, after.count)
        return result
    }

    private func mark(_ page: PDFPage?, looks: Bool) -> Int {
        guard let page else { return 0 }
        var hasher = Hasher()
        hasher.combine(page.string)
        let size = Self.size(of: page)
        hasher.combine(size.width)
        hasher.combine(size.height)
        if looks, let grey = grey(page, width: 160) { for value in grey.values { hasher.combine(value) } }
        return hasher.finalize()
    }

    private struct Grey {
        let width, height: Int
        let values: [UInt8]
    }

    private func grey(_ page: PDFPage, width: Int) -> Grey? {
        let size = Self.size(of: page)
        let height = min(width * 4, max(1, Int((CGFloat(width) * size.height / size.width).rounded())))
        guard let context = draw(page, width: width, height: height, space: CGColorSpaceCreateDeviceGray(), .none),
            let data = context.data
        else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var values: [UInt8] = []
        values.reserveCapacity(width * height)
        for row in 0..<height {
            values.append(contentsOf: UnsafeBufferPointer(start: bytes + row * context.bytesPerRow, count: width))
        }
        return Grey(width: width, height: height, values: values)
    }

    // The regions of two pages that do not look the same.
    private func differences(_ old: PDFPage, _ new: PDFPage) -> ([CGRect], [CGRect]) {
        guard let before = grey(old, width: 400), let after = grey(new, width: 400), before.height == after.height
        else {
            return ([], [])
        }
        let cell = 8
        let (columns, rows) = ((before.width + cell - 1) / cell, (before.height + cell - 1) / cell)
        var changed = [Bool](repeating: false, count: columns * rows)
        for y in 0..<before.height {
            for x in 0..<before.width {
                let index = y * before.width + x
                if abs(Int(before.values[index]) - Int(after.values[index])) > 40 {
                    changed[y / cell * columns + x / cell] = true
                }
            }
        }
        var regions: [CGRect] = []
        for start in changed.indices where changed[start] {
            var stack = [start]
            var (left, top, right, bottom) = (columns, rows, 0, 0)
            changed[start] = false
            while let place = stack.popLast() {
                let (x, y) = (place % columns, place / columns)
                (left, top, right, bottom) = (min(left, x), min(top, y), max(right, x + 1), max(bottom, y + 1))
                // Words and letters stand a little apart and still belong to one region.
                for nextY in max(0, y - 1)...min(rows - 1, y + 1) {
                    for nextX in max(0, x - 3)...min(columns - 1, x + 3) where changed[nextY * columns + nextX] {
                        changed[nextY * columns + nextX] = false
                        stack.append(nextY * columns + nextX)
                    }
                }
            }
            regions.append(
                CGRect(
                    x: Double(left) / Double(columns), y: Double(top) / Double(rows),
                    width: Double(right - left) / Double(columns), height: Double(bottom - top) / Double(rows)))
        }
        return (regions, regions)
    }

    private func draw(_ page: PDFPage, width: Int, height: Int, space: CGColorSpace?, _ alpha: CGImageAlphaInfo)
        -> CGContext?
    {
        guard width > 0, height > 0, let space,
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: alpha.rawValue)
        else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let size = Self.size(of: page)
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        page.draw(with: .cropBox, to: context)
        return context
    }

    private static func size(of page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox).size
        let size = page.rotation % 180 == 0 ? box : CGSize(width: box.height, height: box.width)
        return CGSize(width: max(size.width, 1), height: max(size.height, 1))
    }
}
