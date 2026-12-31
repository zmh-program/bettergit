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

// The bar beside lines that are talked about goes on beside the talk itself.
class RailCell: UITableViewCell {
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

    override func layoutSubviews() {
        super.layoutSubviews()
        rail.frame = CGRect(x: safeAreaInsets.left, y: 0, width: 3, height: bounds.height)
        bringSubviewToFront(rail)
    }

    // Shows where a jump has landed.
    func flash() {
        let light = UIView(frame: bounds)
        light.backgroundColor = Theme.attention.withAlphaComponent(0.22)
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
    private let symbol = UIImageView()
    private let label = UILabel()
    private let file = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    var onFile: () -> Void = {}

    static var font: UIFont { Theme.font(12.5, .medium, limit: 22) }
    static var height: CGFloat { max(36, (font.lineHeight + 18).rounded()) }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = Theme.gap
        let pressed = UIView()
        pressed.backgroundColor = Theme.hover
        selectedBackgroundView = pressed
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
            symbol.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            symbol.widthAnchor.constraint(equalToConstant: 22),
            symbol.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: symbol.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: symbol.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            label.trailingAnchor.constraint(equalTo: file.leadingAnchor, constant: -4),
            file.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            file.widthAnchor.constraint(equalToConstant: 48),
            file.topAnchor.constraint(equalTo: contentView.topAnchor),
            file.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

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
                        .foregroundColor: Theme.faint,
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
    private let name = UILabel()
    private let folder = UILabel()
    private let delta = UILabel()
    private let chevron = UIImageView()
    private let line = UIView()
    var onTap: () -> Void = {}
    var menu: () -> UIMenu? = { nil }

    private static var nameFont: UIFont { Theme.font(14.5, .semibold, limit: 24) }
    private static var folderFont: UIFont { Theme.font(12, limit: 19) }
    static var height: CGFloat { (nameFont.lineHeight + folderFont.lineHeight + 17).rounded() }

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        let plate = UIView()
        plate.backgroundColor = Theme.raised
        backgroundView = plate
        name.textColor = Theme.text
        name.lineBreakMode = .byTruncatingMiddle
        folder.textColor = Theme.secondary
        folder.lineBreakMode = .byTruncatingHead
        delta.setContentCompressionResistancePriority(.required, for: .horizontal)
        delta.setContentHuggingPriority(.required, for: .horizontal)
        chevron.image = UIImage(systemName: "chevron.down")
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        chevron.tintColor = Theme.faint
        chevron.contentMode = .center
        line.backgroundColor = Theme.line
        let titles = UIStackView(arrangedSubviews: [name, folder])
        titles.axis = .vertical
        titles.spacing = 1
        for view in [mark, titles, delta, chevron, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            mark.widthAnchor.constraint(equalToConstant: 16),
            mark.heightAnchor.constraint(equalToConstant: 16),
            mark.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            titles.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 11),
            titles.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            delta.leadingAnchor.constraint(equalTo: titles.trailingAnchor, constant: 10),
            delta.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            chevron.leadingAnchor.constraint(equalTo: delta.trailingAnchor, constant: 6),
            chevron.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            chevron.widthAnchor.constraint(equalToConstant: 20),
            chevron.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            line.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        contentView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
        contentView.addInteraction(UIContextMenuInteraction(delegate: self))
        contentView.isAccessibilityElement = true
        contentView.accessibilityTraits = [.header, .button]
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ leaf: Leaf) {
        mark.isHidden = false
        mark.status = leaf.file.status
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
            "\(leaf.name), \(leaf.file.status.title), \(leaf.file.additions) added, \(leaf.file.deletions) removed"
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
}

extension FileHeader: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let menu = menu() else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in menu })
    }
}
