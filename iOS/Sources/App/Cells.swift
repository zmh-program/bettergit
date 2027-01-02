import UIKit

final class InkView: UIView {
    private var ink: Ink?
    private var setting: Setting?
    private var breaks: [Int] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
            (view: Self, _) in view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ ink: Ink, _ setting: Setting, _ breaks: [Int]) {
        (self.ink, self.setting, self.breaks) = (ink, setting, breaks)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ink, let setting, let context = UIGraphicsGetCurrentContext() else { return }
        setting.draw(ink, breaks: breaks, in: context)
    }
}

// The ground of what stands between the code: the title of a file, or lines that are left out. It lights up at once and
// takes its time to go out.
final class Plate: UIView {
    private let color: UIColor

    init(_ color: UIColor, radius: CGFloat) {
        self.color = color
        super.init(frame: .zero)
        backgroundColor = color
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    var isLit = false {
        didSet {
            guard isLit != oldValue else { return }
            layer.removeAnimation(forKey: "backgroundColor")
            guard !isLit else {
                backgroundColor = Theme.hover
                return
            }
            UIView.animate(withDuration: 0.4, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.backgroundColor = self.color
            }
        }
    }

    // As far from the edges as the rows of a list light up.
    func fill(_ view: UIView, _ gap: CGFloat) {
        view.insertSubview(self, at: 0)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            topAnchor.constraint(equalTo: view.topAnchor, constant: gap),
            bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -gap),
        ])
    }
}

// Says when its rows have been laid out, which the table also does when nothing on the page asked for it, and how far
// down the page was before. The table can move the page itself while it does that.
final class RowTable: UITableView {
    var onLayout: ((CGFloat) -> Void)?

    override func layoutSubviews() {
        let before = contentOffset.y
        super.layoutSubviews()
        onLayout?(before)
    }
}

// A row that can have a bar beside it, for the lines that are talked about.
class RailCell: UITableViewCell {
    // How what it shows is cut out of the page.
    var shape: (gap: CGSize, radius: CGFloat) { (CGSize(width: 8, height: 5), 16) }
    // Tells the height it takes, which the table also asks of a row that is not in view.
    var onFit: ((CGFloat) -> Void)?
    private let rail = UIView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        rail.backgroundColor = Theme.attention
        rail.isUserInteractionEnabled = false
        addSubview(rail)
    }

    required init?(coder: NSCoder) { fatalError() }

    var hasRail: Bool {
        get { !rail.isHidden }
        set { rail.isHidden = !newValue }
    }

    // The bar goes on beside the next line that is talked about, and is round where it ends.
    func endRail(above: Bool, below: Bool) {
        rail.layer.cornerRadius = above || below ? 3 : 0
        rail.layer.maskedCorners = CACornerMask(
            (above ? [.layerMaxXMinYCorner] : []) + (below ? [.layerMaxXMaxYCorner] : []))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        rail.frame = CGRect(x: safeAreaInsets.left, y: 0, width: 3, height: bounds.height)
        bringSubviewToFront(rail)
    }

    override func systemLayoutSizeFitting(
        _ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
        verticalFittingPriority vertical: UILayoutPriority
    ) -> CGSize {
        let size = super.systemLayoutSizeFitting(
            targetSize, withHorizontalFittingPriority: horizontal, verticalFittingPriority: vertical)
        onFit?(size.height)
        return size
    }

    private var past: UIView?

    // Goes over from what it showed before to what it shows now, also where it has become larger.
    func dissolve(from picture: UIView) {
        past?.removeFromSuperview()
        let past = UIView(frame: bounds)
        past.backgroundColor = backgroundColor
        past.isUserInteractionEnabled = false
        past.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        past.addSubview(picture)
        addSubview(past)
        self.past = past
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            past.alpha = 0
        } completion: { _ in
            past.removeFromSuperview()
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        past?.removeFromSuperview()
    }

    // Shows where a jump has landed.
    func flash() {
        let light = UIView(frame: contentView.frame.insetBy(dx: shape.gap.width, dy: shape.gap.height))
        light.backgroundColor = Theme.attention.withAlphaComponent(0.22)
        light.layer.cornerRadius = shape.radius
        light.layer.cornerCurve = .continuous
        light.isUserInteractionEnabled = false
        light.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(light)
        UIView.animate(withDuration: 0.7, delay: 0.35, options: [.curveEaseOut, .allowUserInteraction]) {
            light.alpha = 0
        } completion: { _ in
            light.removeFromSuperview()
        }
    }
}

final class InkCell: RailCell {
    override var shape: (gap: CGSize, radius: CGFloat) { (CGSize(width: 4, height: 0), 6) }
    private let page = InkView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        page.frame = contentView.bounds
        page.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(page)
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ ink: Ink, _ setting: Setting, _ breaks: [Int]) {
        page.show(ink, setting, breaks)
        hasRail = ink.isDiscussed
        let side: String?
        switch ink.kind {
        case .addition: (backgroundColor, side) = (Theme.addedRow, "Added")
        case .deletion: (backgroundColor, side) = (Theme.removedRow, "Removed")
        default: (backgroundColor, side) = (Theme.surface, nil)
        }
        let place = ink.number.map { "line \($0)" }
        accessibilityLabel = [side, place].compactMap { $0 }.joined(separator: " ")
        accessibilityValue = ink.text.trimmingCharacters(in: .whitespaces)
        accessibilityTraits = ink.cut == nil ? .none : .button
    }
}

// Stands for the unchanged lines between two places of a change, and opens them where they are.
final class GapCell: UITableViewCell {
    let plate = Plate(Theme.gap, radius: 12)
    private let symbol = UIImageView()
    private let label = UILabel()
    private let file = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    var onFile: () -> Void = {}

    static var font: UIFont { Theme.font(12.5, .medium, limit: 22) }
    static var height: CGFloat { max(40, (font.lineHeight + 22).rounded()) }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = Theme.surface
        selectionStyle = .none
        plate.fill(contentView, 4)
        symbol.tintColor = Theme.secondary
        symbol.contentMode = .center
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        file.setImage(
            UIImage(
                systemName: "doc.text", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)),
            for: .normal)
        file.tintColor = Theme.secondary
        file.accessibilityLabel = "Open whole file"
        file.addAction(UIAction { [weak self] _ in self?.onFile() }, for: .primaryActionTriggered)
        spinner.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
        for view in [symbol, label, file, spinner] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            symbol.leadingAnchor.constraint(equalTo: plate.leadingAnchor, constant: 7),
            symbol.widthAnchor.constraint(equalToConstant: 22),
            symbol.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: symbol.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: symbol.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            label.trailingAnchor.constraint(equalTo: file.leadingAnchor, constant: -4),
            file.trailingAnchor.constraint(equalTo: plate.trailingAnchor),
            file.widthAnchor.constraint(equalToConstant: 46),
            file.topAnchor.constraint(equalTo: contentView.topAnchor),
            file.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setHighlighted(_ isHighlighted: Bool, animated: Bool) {
        super.setHighlighted(isHighlighted, animated: animated)
        plate.isLit = isHighlighted
    }

    func show(count: Int?, scope: String, isBusy: Bool, hasFailed: Bool) {
        let title =
            hasFailed
            ? "Couldn’t load the file. Tap to try again." : count?.counted("unchanged line") ?? "Rest of the file"
        let text = NSMutableAttributedString(
            string: title,
            attributes: [.font: Self.font, .foregroundColor: hasFailed ? Theme.warning : Theme.secondary])
        if !scope.isEmpty, !hasFailed {
            text.append(
                NSAttributedString(
                    string: "   \(scope)",
                    attributes: [
                        .font: UIFont.monospacedSystemFont(ofSize: Self.font.pointSize - 1.5, weight: .regular),
                        .foregroundColor: Theme.secondary,
                    ]))
        }
        label.attributedText = text
        symbol.image = UIImage(systemName: count == nil ? "chevron.down" : "chevron.up.chevron.down")
        setBusy(isBusy)
        isAccessibilityElement = false
        label.accessibilityTraits = .button
        label.accessibilityHint = "Shows the lines here"
    }

    // A file that is there right away should not flash a spinner.
    func setBusy(_ isBusy: Bool) {
        spinner.layer.removeAllAnimations()
        symbol.layer.removeAllAnimations()
        (spinner.alpha, symbol.alpha) = (0, 1)
        guard isBusy else { return spinner.stopAnimating() }
        spinner.startAnimating()
        UIView.animate(withDuration: 0.15, delay: 0.2) { (self.spinner.alpha, self.symbol.alpha) = (1, 0) }
    }
}

final class FileHeader: UITableViewHeaderFooterView {
    private let mark = MarkImageView()
    // Stands in its place once the file was put away.
    private let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    private let name = UILabel()
    private let folder = UILabel()
    private let delta = UILabel()
    private let chevron = UIImageView()
    private let plate = Plate(Theme.raised, radius: 14)
    var onTap: () -> Void = {}
    var menu: () -> UIMenu? = { nil }

    private static var nameFont: UIFont { Theme.font(14.5, .semibold, limit: 24) }
    private static var folderFont: UIFont { Theme.font(12, limit: 19) }
    static var height: CGFloat { (nameFont.lineHeight + folderFont.lineHeight + 17).rounded() }

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        // It stays at the top while the code passes under it.
        let ground = UIView()
        ground.backgroundColor = Theme.surface
        backgroundView = ground
        plate.fill(contentView, 3)
        check.tintColor = Theme.added
        check.contentMode = .scaleAspectFit
        name.lineBreakMode = .byTruncatingMiddle
        folder.textColor = Theme.secondary
        folder.lineBreakMode = .byTruncatingHead
        delta.setContentCompressionResistancePriority(.required, for: .horizontal)
        delta.setContentHuggingPriority(.required, for: .horizontal)
        chevron.image = UIImage(systemName: "chevron.down")
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        chevron.tintColor = Theme.faint
        chevron.contentMode = .center
        let titles = UIStackView(arrangedSubviews: [name, folder])
        titles.axis = .vertical
        titles.spacing = 1
        for view in [mark, check, titles, delta, chevron] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: plate.leadingAnchor, constant: 11),
            mark.widthAnchor.constraint(equalToConstant: 16),
            mark.heightAnchor.constraint(equalToConstant: 16),
            mark.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            check.centerXAnchor.constraint(equalTo: mark.centerXAnchor),
            check.centerYAnchor.constraint(equalTo: mark.centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: 19),
            check.heightAnchor.constraint(equalToConstant: 19),
            titles.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 10),
            titles.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            delta.leadingAnchor.constraint(equalTo: titles.trailingAnchor, constant: 10),
            delta.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            chevron.leadingAnchor.constraint(equalTo: delta.trailingAnchor, constant: 6),
            chevron.trailingAnchor.constraint(equalTo: plate.trailingAnchor, constant: -8),
            chevron.widthAnchor.constraint(equalToConstant: 20),
            chevron.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
        contentView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
        contentView.addInteraction(UIContextMenuInteraction(delegate: self))
        contentView.isAccessibilityElement = true
        contentView.accessibilityTraits = [.header, .button]
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ leaf: Leaf, isViewed: Bool) {
        mark.status = leaf.file.status
        check.isHidden = !isViewed
        mark.isHidden = isViewed
        name.textColor = isViewed ? Theme.secondary : Theme.text
        (name.font, folder.font) = (Self.nameFont, Self.folderFont)
        name.text = leaf.name
        folder.text = leaf.folder
        folder.isHidden = leaf.folder.isEmpty
        let text = NSMutableAttributedString()
        let font = UIFont.monospacedDigitSystemFont(ofSize: Theme.font(12.5, limit: 20).pointSize, weight: .medium)
        func add(_ value: String, _ color: UIColor) {
            text.append(
                NSAttributedString(
                    string: text.length > 0 ? " \(value)" : value, attributes: [.font: font, .foregroundColor: color]))
        }
        if leaf.file.additions > 0 { add("+\(leaf.file.additions.grouped)", Theme.added) }
        if leaf.file.deletions > 0 { add("−\(leaf.file.deletions.grouped)", Theme.removed) }
        delta.attributedText = text
        turn(leaf.isFolded, animated: false)
        contentView.accessibilityLabel =
            (isViewed ? "Viewed, " : "")
            + "\(leaf.name), \(leaf.file.status.title), \(leaf.file.additions) added, \(leaf.file.deletions) removed"
        contentView.accessibilityHint = leaf.folder
    }

    func turn(_ isFolded: Bool, animated: Bool) {
        contentView.accessibilityValue = isFolded ? "Collapsed" : "Expanded"
        let change = { self.chevron.transform = isFolded ? CGAffineTransform(rotationAngle: -.pi / 2) : .identity }
        guard animated, !UIAccessibility.isReduceMotionEnabled else { return change() }
        UIView.animate(
            withDuration: 0.25, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction], animations: change)
    }

    @objc private func tap() { onTap() }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        plate.isLit = true
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        plate.isLit = false
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        plate.isLit = false
    }
}

extension FileHeader: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let menu = menu() else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in menu })
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
        highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        contentView.preview(plate.frame, radius: 14, on: Theme.raised)
    }
}

extension UIView {
    // What is lifted off the page for a menu, in the shape that it has there.
    func preview(_ part: CGRect, radius: CGFloat, on color: UIColor) -> UITargetedPreview {
        let look = UIPreviewParameters()
        look.visiblePath = UIBezierPath(roundedRect: part, cornerRadius: radius)
        look.backgroundColor = color
        return UITargetedPreview(view: self, parameters: look)
    }
}

extension UITableView {
    // The same for a line of code, or for lines that are left out. The menu is named after the row.
    func preview(for menu: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let path = menu.identifier as? NSIndexPath, let cell = cellForRow(at: path as IndexPath),
            cell.window != nil
        else { return nil }
        if let gap = cell as? GapCell {
            return gap.contentView.preview(gap.plate.frame, radius: gap.plate.layer.cornerRadius, on: Theme.gap)
        }
        guard let line = cell as? InkCell else { return nil }
        return line.contentView.preview(
            line.contentView.bounds.insetBy(dx: line.shape.gap.width, dy: 0), radius: 10,
            on: line.backgroundColor ?? Theme.surface)
    }
}
