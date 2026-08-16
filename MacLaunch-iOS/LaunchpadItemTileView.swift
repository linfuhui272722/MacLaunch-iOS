import UIKit
import QuartzCore

// MARK: - Page view (handles tap-on-empty-to-dismiss)

final class LaunchpadPageView: UIView {
    var pageIndex = 0
    var dismissAction: (() -> Void)?
    private var beginPoint = CGPoint.zero
    private var hasMoved = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        if let touch = touches.first {
            beginPoint = touch.location(in: self)
            hasMoved = false
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        if let touch = touches.first {
            let point = touch.location(in: self)
            if hypot(point.x - beginPoint.x, point.y - beginPoint.y) > 4 {
                hasMoved = true
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        if !hasMoved {
            // Only dismiss when the touch landed on the page itself, not a tile.
            if let touch = touches.first {
                let point = touch.location(in: self)
                if hitTest(point, with: event) === self {
                    dismissAction?()
                }
            }
        }
    }
}

// MARK: - Tile view

final class LaunchpadItemTileView: UIView {
    let item: LaunchpadItem
    private let style: LaunchpadTileStyle
    weak var dragOwner: LaunchpadPagingView?
    private let openAction: (InstalledApp) -> Void
    private let revealAction: (InstalledApp) -> Void
    private let openFolderAction: (String) -> Void
    private let iconContainer = UIView()
    private let imageView = UIImageView()
    private let folderBackground = UIView()
    private var folderPreviewViews: [UIImageView] = []
    private let titleField = UILabel()
    private var beginPoint = CGPoint.zero
    private var isDraggingItem = false
    private var longPressGesture: UILongPressGestureRecognizer?
    private var touchStartTime: TimeInterval = 0

    init(
        item: LaunchpadItem,
        style: LaunchpadTileStyle,
        openAction: @escaping (InstalledApp) -> Void,
        revealAction: @escaping (InstalledApp) -> Void,
        openFolderAction: @escaping (String) -> Void
    ) {
        self.item = item
        self.style = style
        self.openAction = openAction
        self.revealAction = revealAction
        self.openFolderAction = openFolderAction
        super.init(frame: .zero)

        backgroundColor = .clear
        layer.cornerRadius = style.iconSize * 0.19
        layer.masksToBounds = false
        isAccessibilityElement = true
        accessibilityLabel = item.name
        accessibilityTraits = .button

        iconContainer.backgroundColor = .clear
        iconContainer.layer.masksToBounds = false
        addSubview(iconContainer)

        imageView.contentMode = .scaleToFill
        imageView.layer.masksToBounds = true
        imageView.layer.cornerRadius = style.iconSize * 0.2237
        imageView.layer.cornerCurve = .continuous
        // Shadow lives on iconContainer (which does not clip) so the rounded
        // mask above does not cut the drop shadow off.
        iconContainer.layer.shadowColor = UIColor.black.cgColor
        iconContainer.layer.shadowOpacity = 0.3
        iconContainer.layer.shadowRadius = style.iconSize * 0.085
        iconContainer.layer.shadowOffset = CGSize(width: 0, height: -style.iconSize * 0.05)
        iconContainer.addSubview(imageView)

        folderBackground.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        folderBackground.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        folderBackground.layer.borderWidth = 1
        folderBackground.layer.cornerRadius = style.iconSize * 0.21
        folderBackground.layer.shadowColor = UIColor.black.cgColor
        folderBackground.layer.shadowOpacity = 0.25
        folderBackground.layer.shadowRadius = style.iconSize * 0.085
        folderBackground.layer.shadowOffset = CGSize(width: 0, height: -style.iconSize * 0.05)
        iconContainer.addSubview(folderBackground)

        configureIcon()

        titleField.text = item.name
        titleField.font = .systemFont(ofSize: style.titleFontSize, weight: .semibold)
        titleField.textColor = UIColor.white.withAlphaComponent(0.96)
        titleField.textAlignment = .center
        titleField.numberOfLines = 2
        titleField.lineBreakMode = .byTruncatingTail
        titleField.layer.shadowColor = UIColor.black.cgColor
        titleField.layer.shadowOpacity = 0.8
        titleField.layer.shadowRadius = 2
        titleField.layer.shadowOffset = CGSize(width: 0, height: -1)
        addSubview(titleField)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.18
        longPress.allowableMovement = 8
        addGestureRecognizer(longPress)
        longPressGesture = longPress

        let interaction = UIContextMenuInteraction(delegate: self)
        addInteraction(interaction)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let iconX = (bounds.width - style.iconSize) / 2
        iconContainer.frame = CGRect(
            x: iconX,
            y: 0,
            width: style.iconSize,
            height: style.iconSize
        )
        imageView.frame = iconContainer.bounds
        folderBackground.frame = iconContainer.bounds

        let previewPad = style.iconSize * 0.105
        let previewGap = style.iconSize * 0.085
        let previewSize = (style.iconSize - previewPad * 2 - previewGap) / 2
        let secondOrigin = previewPad + previewSize + previewGap
        let positions = [
            CGPoint(x: previewPad, y: previewPad),
            CGPoint(x: secondOrigin, y: previewPad),
            CGPoint(x: previewPad, y: secondOrigin),
            CGPoint(x: secondOrigin, y: secondOrigin)
        ]
        for (index, preview) in folderPreviewViews.enumerated() {
            preview.frame = CGRect(origin: positions[index], size: CGSize(width: previewSize, height: previewSize))
        }
        titleField.frame = CGRect(
            x: 0,
            y: style.iconSize + style.iconTitleSpacing,
            width: bounds.width,
            height: style.titleHeight
        )
    }

    func mergeTargetFrame(using tileFrame: CGRect) -> CGRect {
        CGRect(
            x: tileFrame.minX,
            y: tileFrame.minY - style.iconSize * 0.15,
            width: tileFrame.width,
            height: min(tileFrame.height, style.iconSize * 1.3)
        )
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            beginPoint = gesture.location(in: self)
            animatePressed(true)
            isDraggingItem = dragOwner?.beginDragging(self, with: gesture) == true

        case .changed:
            if isDraggingItem {
                dragOwner?.updateDragging(self, with: gesture)
            }

        case .ended, .cancelled, .failed:
            if isDraggingItem {
                isDraggingItem = false
                dragOwner?.endDragging(self, with: gesture)
            } else {
                animatePressed(false)
            }

        default:
            break
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard !isDraggingItem else { return }
        activateItem()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        touchStartTime = CACurrentMediaTime()
        animatePressed(true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        animatePressed(false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        animatePressed(false)
    }

    func setDragging(_ dragging: Bool) {
        alpha = dragging ? 0.94 : 1
        layer.zPosition = dragging ? 100 : 0
        setIconScale(dragging ? 1.08 : 1, duration: 0.14)
    }

    func setMergeHighlighted(_ highlighted: Bool) {
        layer.backgroundColor = highlighted
            ? UIColor.white.withAlphaComponent(0.12).cgColor
            : UIColor.clear.cgColor
        setIconScale(highlighted ? 1.13 : 1, duration: 0.18)
    }

    func snapshotImage() -> UIImage? {
        let renderer = UIGraphicsImageRenderer(size: bounds.size)
        return renderer.image { _ in
            self.layer.render(in: UIGraphicsGetCurrentContext()!)
        }
    }

    private func configureIcon() {
        switch item.content {
        case .app(let app):
            imageView.image = app.icon
            imageView.isHidden = false
            folderBackground.isHidden = true

        case .folder(let folder):
            imageView.isHidden = true
            folderBackground.isHidden = false
            for app in folder.apps.prefix(4) {
                let preview = UIImageView()
                preview.image = app.icon
                preview.contentMode = .scaleToFill
                preview.layer.masksToBounds = true
                preview.layer.cornerRadius = style.iconSize * 0.05
                preview.layer.cornerCurve = .continuous
                folderBackground.addSubview(preview)
                folderPreviewViews.append(preview)
            }
        }
    }

    private func setIconScale(_ scale: CGFloat, duration: CFTimeInterval) {
        let layer = iconContainer.layer
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()
    }

    private func animatePressed(_ pressed: Bool) {
        let layer = iconContainer.layer
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        layer.opacity = pressed ? 0.82 : 1
        CATransaction.commit()
    }

    private func activateItem() {
        switch item.content {
        case .app(let app):
            openAction(app)
        case .folder(let folder):
            openFolderAction(folder.id)
        }
    }
}

// MARK: - Context menu (Finder-equivalent reveal)

extension LaunchpadItemTileView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard item.app != nil else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let open = UIAction(title: "打开") { _ in
                if let app = self.item.app { self.openAction(app) }
            }
            let reveal = UIAction(title: "在系统中显示") { _ in
                if let app = self.item.app { self.revealAction(app) }
            }
            return UIMenu(title: "", children: [open, reveal])
        }
    }
}
