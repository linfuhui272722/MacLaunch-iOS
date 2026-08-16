import UIKit
import QuartzCore

// MARK: - Paging view

final class LaunchpadPagingView: UIView {
    var pageDidChange: ((Int) -> Void)?

    private let scrollView = UIView()
    private let documentView = UIView()
    private var pages: [[LaunchpadItem]] = []
    private var columnCount = 1
    private var rowCount = 1
    private var horizontalInset: CGFloat = 56
    private var openAction: ((InstalledApp) -> Void)?
    private var revealAction: ((InstalledApp) -> Void)?
    private var openFolderAction: ((String) -> Void)?
    private var moveAction: ((String, String) -> Void)?
    private var mergeAction: ((String, String) -> Void)?
    private var allowsEditing = true
    private var dismissAction: (() -> Void)?
    private var contentSignature = ""
    private var lastLayoutSize = CGSize.zero
    private var currentPage = 0
    private var gestureStartPage = 0
    private var accumulatedScroll: CGFloat = 0
    private var lastInputWasPrecise = false
    private var isInteracting = false
    private var isSnapping = false
    private var snapWorkItem: DispatchWorkItem?
    private var displayLink: CADisplayLink?
    private var lastDisplayTimestamp: CFTimeInterval = 0
    private var displayedOffset: CGFloat = 0
    private var targetOffset: CGFloat = 0
    private var scrollVelocity: CGFloat = 0
    private var pendingPage = 0
    private var reportedPage = 0
    private weak var draggingTile: LaunchpadItemTileView?
    private var dragProxy: UIImageView?
    private weak var dragOriginalPage: LaunchpadPageView?
    private var dragOriginalFrame = CGRect.zero
    private var dragPageTiles: [LaunchpadItemTileView] = []
    private var dragPageFrames: [CGRect] = []
    private var proposedReorderTargetID: String?
    private var isShowingReorderPreview = false
    private var dragGrabOffset = CGPoint.zero
    private weak var hoveredTile: LaunchpadItemTileView?
    private var hoverBecameMergeTarget = false
    private var hoverWorkItem: DispatchWorkItem?
    private var reorderWorkItem: DispatchWorkItem?
    private var pendingReorderTargetID: String?
    private var edgePageWorkItem: DispatchWorkItem?
    private var lastDragLocationInSelf = CGPoint.zero
    private var panGesture: UIPanGestureRecognizer?

    override init(frame frameRect: CGRect) {
        super.init(frame: frameRect)
        backgroundColor = .clear
        clipsToBounds = true

        scrollView.backgroundColor = .clear
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        documentView.backgroundColor = .clear
        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(documentView)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        scrollView.addGestureRecognizer(pan)
        panGesture = pan
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        displayLink?.invalidate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        lastDisplayTimestamp = 0

        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(displayLinkDidFire(_:)))
        let maximumRefreshRate = Float(window?.screen.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: min(60, maximumRefreshRate),
            maximum: maximumRefreshRate,
            preferred: maximumRefreshRate
        )
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        displayLink = link
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds

        guard bounds.width > 0, bounds.height > 0 else { return }
        if lastLayoutSize != bounds.size {
            lastLayoutSize = bounds.size
            rebuildPages()
            setPage(currentPage, animated: false)
        }
    }

    func update(
        pages: [[LaunchpadItem]],
        columnCount: Int,
        rowCount: Int,
        horizontalInset: CGFloat,
        openAction: @escaping (InstalledApp) -> Void,
        revealAction: @escaping (InstalledApp) -> Void,
        openFolderAction: @escaping (String) -> Void,
        moveAction: @escaping (String, String) -> Void,
        mergeAction: @escaping (String, String) -> Void,
        allowsEditing: Bool,
        dismissAction: @escaping () -> Void
    ) {
        self.openAction = openAction
        self.revealAction = revealAction
        self.openFolderAction = openFolderAction
        self.moveAction = moveAction
        self.mergeAction = mergeAction
        self.allowsEditing = allowsEditing
        self.dismissAction = dismissAction

        let signature = pages
            .flatMap { $0 }
            .map(\.id)
            .joined(separator: "\u{1F}")
            + "|\(columnCount)|\(rowCount)|\(horizontalInset)"

        guard signature != contentSignature else { return }
        contentSignature = signature
        self.pages = pages
        self.columnCount = max(1, columnCount)
        self.rowCount = max(1, rowCount)
        self.horizontalInset = horizontalInset
        currentPage = min(currentPage, max(0, pages.count - 1))
        rebuildPages()
    }

    func setPage(_ page: Int, animated: Bool) {
        guard bounds.width > 0 else { return }
        let targetPage = min(max(0, page), max(0, pages.count - 1))
        let target = CGFloat(targetPage) * bounds.width

        if (isInteracting || isSnapping), targetPage == reportedPage {
            return
        }

        guard animated, targetPage != currentPage else {
            currentPage = targetPage
            pendingPage = targetPage
            displayedOffset = target
            targetOffset = target
            scrollVelocity = 0
            isSnapping = false
            documentView.frame.origin.x = -target
            displayLink?.isPaused = true
            reportPage(targetPage)
            return
        }

        animate(to: targetPage)
    }

    // MARK: - Horizontal swipe paging

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        // Do not interfere with tile dragging.
        guard draggingTile == nil, pages.count > 1, bounds.width > 0 else { return }

        let translation = gesture.translation(in: self)
        let velocity = gesture.velocity(in: self)
        let isPrecise = abs(velocity.x) < 60 // treat slow drags as precise trackpad-like input

        switch gesture.state {
        case .began:
            snapWorkItem?.cancel()
            snapWorkItem = nil
            isInteracting = true
            isSnapping = false
            gestureStartPage = nearestPage()
            accumulatedScroll = 0
            displayedOffset = -documentView.frame.origin.x
            targetOffset = displayedOffset
            scrollVelocity *= 0.35
            lastInputWasPrecise = isPrecise

        case .changed:
            snapWorkItem?.cancel()
            snapWorkItem = nil
            if !isInteracting {
                isInteracting = true
                isSnapping = false
                gestureStartPage = nearestPage()
                accumulatedScroll = 0
                displayedOffset = -documentView.frame.origin.x
                targetOffset = displayedOffset
            }
            lastInputWasPrecise = isPrecise
            let movement = -translation.x
            applyScrollInput(movement: movement, phase: .changed)

            // Reset translation accumulator so each callback is incremental.
            gesture.setTranslation(.zero, in: self)

        case .ended, .cancelled, .failed:
            // Use flick velocity to carry momentum into the snap decision.
            if abs(velocity.x) > 60 {
                accumulatedScroll += -velocity.x * 0.12
            }
            scheduleSnap(after: 0.015)

        default:
            break
        }
    }

    private func applyScrollInput(movement: CGFloat, phase: UIPanGestureRecognizer.State) {
        let lastPage = max(0, pages.count - 1)
        let maximumOffset = CGFloat(lastPage) * bounds.width
        let boundaryTolerance: CGFloat = 0.5
        let isPastFirstPage = gestureStartPage == 0
            && targetOffset <= boundaryTolerance
            && movement < 0
        let isPastLastPage = gestureStartPage == lastPage
            && targetOffset >= maximumOffset - boundaryTolerance
            && movement > 0

        if isPastFirstPage || isPastLastPage {
            targetOffset = isPastFirstPage ? 0 : maximumOffset
            displayedOffset = targetOffset
            accumulatedScroll = 0
            scrollVelocity = 0
            documentView.frame.origin.x = -targetOffset
            if phase == .ended || phase == .cancelled {
                scheduleSnap(after: 0.01)
            } else {
                scheduleSnap(after: lastInputWasPrecise ? 0.06 : 0.1)
            }
            return
        }

        accumulatedScroll += movement
        targetOffset = min(
            max(0, targetOffset + movement),
            maximumOffset
        )
        displayLink?.isPaused = false
    }

    private func scheduleSnap(after delay: TimeInterval) {
        snapWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.finishInteraction()
        }
        snapWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func finishInteraction() {
        guard isInteracting else { return }

        let pageWidth = bounds.width
        let startOrigin = CGFloat(gestureStartPage) * pageWidth
        let displacement = targetOffset - startOrigin
        let threshold = min(pageWidth * 0.14, 150)
        let inputThreshold: CGFloat = lastInputWasPrecise ? 26 : 12
        var targetPage = gestureStartPage

        if abs(displacement) >= threshold || abs(accumulatedScroll) >= inputThreshold {
            let direction = abs(displacement) > 0.5
                ? displacement
                : accumulatedScroll
            targetPage += direction > 0 ? 1 : -1
        }

        targetPage = min(max(0, targetPage), max(0, pages.count - 1))
        animate(to: targetPage)
    }

    private func animate(to page: Int) {
        let targetPage = min(max(0, page), max(0, pages.count - 1))
        pendingPage = targetPage
        targetOffset = CGFloat(targetPage) * bounds.width
        isInteracting = false
        isSnapping = true
        accumulatedScroll = 0
        displayLink?.isPaused = false
    }

    @objc private func displayLinkDidFire(_ link: CADisplayLink) {
        guard bounds.width > 0 else { return }

        let timestamp = link.timestamp
        let rawDelta = lastDisplayTimestamp > 0
            ? timestamp - lastDisplayTimestamp
            : link.duration
        lastDisplayTimestamp = timestamp
        let deltaTime = CGFloat(min(max(rawDelta, 1.0 / 240.0), 1.0 / 30.0))

        let stiffness: CGFloat
        let damping: CGFloat
        if isInteracting {
            stiffness = lastInputWasPrecise ? 520 : 300
            damping = lastInputWasPrecise ? 44 : 34
        } else {
            stiffness = 210
            damping = 29
        }

        let acceleration = (targetOffset - displayedOffset) * stiffness
            - scrollVelocity * damping
        scrollVelocity += acceleration * deltaTime
        displayedOffset += scrollVelocity * deltaTime

        let maximumOffset = CGFloat(max(0, pages.count - 1)) * bounds.width
        displayedOffset = min(max(0, displayedOffset), maximumOffset)
        documentView.frame.origin.x = -displayedOffset
        if draggingTile != nil {
            positionDraggingTile()
            updateHoveredTile(at: lastDragLocationInSelf)
        }
        reportPage(nearestPage())

        guard isSnapping,
              abs(targetOffset - displayedOffset) < 0.35,
              abs(scrollVelocity) < 4
        else {
            return
        }

        displayedOffset = targetOffset
        scrollVelocity = 0
        isSnapping = false
        currentPage = pendingPage
        documentView.frame.origin.x = -targetOffset
        link.isPaused = true
        lastDisplayTimestamp = 0
        reportPage(pendingPage)
    }

    private func reportPage(_ page: Int) {
        guard reportedPage != page else { return }
        reportedPage = page
        pageDidChange?(page)
    }

    private func nearestPage() -> Int {
        guard bounds.width > 0 else { return currentPage }
        return min(
            max(0, Int(round(displayedOffset / bounds.width))),
            max(0, pages.count - 1)
        )
    }

    // MARK: - Dragging

    func beginDragging(
        _ tile: LaunchpadItemTileView,
        with gesture: UIGestureRecognizer
    ) -> Bool {
        guard allowsEditing,
              draggingTile == nil,
              !isInteracting,
              !isSnapping,
              let page = tile.superview as? LaunchpadPageView
        else { return false }

        snapWorkItem?.cancel()
        snapWorkItem = nil
        draggingTile = tile
        dragOriginalPage = page
        dragOriginalFrame = tile.frame
        dragPageTiles = page.subviews
            .compactMap { $0 as? LaunchpadItemTileView }
            .sorted { first, second in
                if abs(first.frame.minY - second.frame.minY) > 1 {
                    return first.frame.minY < second.frame.minY
                }
                return first.frame.minX < second.frame.minX
            }
        dragPageFrames = dragPageTiles.map(\.frame)
        proposedReorderTargetID = nil
        isShowingReorderPreview = false
        let location = gesture.location(in: documentView)
        dragGrabOffset = CGPoint(
            x: location.x - tile.frame.origin.x,
            y: location.y - tile.frame.origin.y
        )
        lastDragLocationInSelf = gesture.location(in: self)

        let frameInDocument = documentView.convert(tile.bounds, from: tile)
        let proxy = UIImageView(frame: frameInDocument)
        proxy.image = tile.snapshotImage()
        proxy.contentMode = .scaleToFill
        proxy.layer.zPosition = 1_000
        proxy.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
        documentView.addSubview(proxy)
        dragProxy = proxy

        tile.alpha = 0
        positionDraggingTile()
        return true
    }

    func updateDragging(
        _ tile: LaunchpadItemTileView,
        with gesture: UIGestureRecognizer
    ) {
        guard draggingTile === tile else { return }
        lastDragLocationInSelf = gesture.location(in: self)
        positionDraggingTile()
        updateHoveredTile(at: lastDragLocationInSelf)
        scheduleEdgePageIfNeeded(at: lastDragLocationInSelf)
    }

    func endDragging(
        _ tile: LaunchpadItemTileView,
        with gesture: UIGestureRecognizer
    ) {
        guard draggingTile === tile else { return }
        lastDragLocationInSelf = gesture.location(in: self)
        updateHoveredTile(at: lastDragLocationInSelf)

        let sourceID = tile.item.id
        let mergeTargetID = hoveredTile?.item.id
        let shouldMerge = mergeTargetID != nil
        let targetID = shouldMerge
            ? mergeTargetID
            : proposedReorderTargetID ?? mergeTargetID
        let hasDropAction = targetID != nil

        cancelDragScheduling()
        hoveredTile?.setMergeHighlighted(false)
        hoveredTile = nil
        hoverBecameMergeTarget = false

        if !hasDropAction {
            applyReorderPreview(targetID: nil, animated: true)
        }
        draggingTile = nil

        dragProxy?.removeFromSuperview()
        dragProxy = nil
        tile.frame = dragOriginalFrame
        tile.alpha = hasDropAction ? 0 : 1
        dragOriginalPage = nil

        dragPageTiles = []
        dragPageFrames = []
        proposedReorderTargetID = nil
        isShowingReorderPreview = false

        guard let targetID, sourceID != targetID else { return }
        if hasDropAction {
            tile.alpha = 0
        }

        DispatchQueue.main.async { [weak self] in
            if shouldMerge {
                self?.mergeAction?(sourceID, targetID)
            } else {
                self?.moveAction?(sourceID, targetID)
            }
        }
    }

    private func positionDraggingTile() {
        guard draggingTile != nil, let dragProxy else { return }
        let point = lastDragLocationInSelf
        let origin = documentView.convert(point, from: self)
        dragProxy.frame = CGRect(
            x: origin.x - dragGrabOffset.x,
            y: origin.y - dragGrabOffset.y,
            width: dragProxy.bounds.width,
            height: dragProxy.bounds.height
        )
    }

    private func updateHoveredTile(at locationInPager: CGPoint) {
        guard let source = draggingTile else { return }
        let visiblePageIndex = nearestPage()
        guard let page = documentView.subviews
            .compactMap({ $0 as? LaunchpadPageView })
            .first(where: { $0.pageIndex == visiblePageIndex })
        else {
            setHoveredTile(nil, source: source)
            setReorderTarget(nil, on: nil, source: source, showsPreview: false)
            return
        }

        let point = page.convert(locationInPager, from: self)
        let candidates = page.subviews
            .compactMap { $0 as? LaunchpadItemTileView }
            .filter { $0 !== source }
        let referenceFrame: (LaunchpadItemTileView) -> CGRect = { [weak self, weak page] tile in
            guard let self,
                  page === self.dragOriginalPage,
                  let index = self.dragPageTiles.firstIndex(where: { $0 === tile }),
                  self.dragPageFrames.indices.contains(index)
            else { return tile.frame }
            return self.dragPageFrames[index]
        }

        let centralTarget = candidates.first { tile in
            tile.mergeTargetFrame(using: referenceFrame(tile)).contains(point)
        }
        if let centralTarget,
           source.item.app != nil,
           centralTarget.item.app != nil || centralTarget.item.folder != nil {
            cancelPendingReorder()
            setReorderTarget(
                centralTarget,
                on: page,
                source: source,
                showsPreview: false
            )
            setHoveredTile(centralTarget, source: source)
            return
        }

        setHoveredTile(nil, source: source)
        let reorderTarget = candidates.min { first, second in
            distance(from: point, to: referenceFrame(first))
                < distance(from: point, to: referenceFrame(second))
        }
        if let reorderTarget,
           distance(from: point, to: referenceFrame(reorderTarget))
                <= max(72, max(reorderTarget.frame.width, reorderTarget.frame.height) * 0.85) {
            scheduleReorderTarget(
                reorderTarget,
                on: page,
                source: source
            )
        } else {
            cancelPendingReorder()
            setReorderTarget(nil, on: page, source: source, showsPreview: false)
        }
    }

    private func scheduleReorderTarget(
        _ target: LaunchpadItemTileView,
        on page: LaunchpadPageView,
        source: LaunchpadItemTileView
    ) {
        reorderWorkItem?.cancel()
        pendingReorderTargetID = target.item.id

        setReorderTarget(target, on: page, source: source, showsPreview: false)

        let targetID = target.item.id
        let workItem = DispatchWorkItem { [weak self, weak target, weak page, weak source] in
            guard let self,
                  let target,
                  let page,
                  let source,
                  self.draggingTile === source,
                  self.hoveredTile == nil,
                  self.pendingReorderTargetID == targetID
            else { return }

            self.reorderWorkItem = nil
            self.pendingReorderTargetID = nil
            self.setReorderTarget(target, on: page, source: source, showsPreview: true)
        }
        reorderWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: workItem)
    }

    private func cancelPendingReorder() {
        reorderWorkItem?.cancel()
        reorderWorkItem = nil
        pendingReorderTargetID = nil
    }

    private func setReorderTarget(
        _ target: LaunchpadItemTileView?,
        on page: LaunchpadPageView?,
        source: LaunchpadItemTileView,
        showsPreview: Bool
    ) {
        let targetID = target?.item.id
        let canPreview = showsPreview && page === dragOriginalPage && target != nil
        guard proposedReorderTargetID != targetID
                || isShowingReorderPreview != canPreview
        else { return }

        proposedReorderTargetID = targetID
        isShowingReorderPreview = canPreview
        applyReorderPreview(
            targetID: canPreview ? targetID : nil,
            animated: true
        )
    }

    private func applyReorderPreview(targetID: String?, animated: Bool) {
        guard dragPageTiles.count == dragPageFrames.count,
              let source = draggingTile
        else { return }

        var previewOrder = dragPageTiles
        if let targetID,
           let sourceIndex = previewOrder.firstIndex(where: { $0 === source }),
           let targetIndex = previewOrder.firstIndex(where: { $0.item.id == targetID }),
           sourceIndex != targetIndex {
            let sourceTile = previewOrder.remove(at: sourceIndex)
            previewOrder.insert(sourceTile, at: min(targetIndex, previewOrder.count))
        }

        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.17 : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        for tile in dragPageTiles where tile !== source {
            guard let destinationIndex = previewOrder.firstIndex(where: { $0 === tile }),
                  dragPageFrames.indices.contains(destinationIndex)
            else { continue }
            tile.frame = dragPageFrames[destinationIndex]
        }
        CATransaction.commit()
    }

    private func setHoveredTile(
        _ target: LaunchpadItemTileView?,
        source: LaunchpadItemTileView
    ) {
        guard hoveredTile !== target else { return }

        hoverWorkItem?.cancel()
        hoverWorkItem = nil
        hoveredTile?.setMergeHighlighted(false)
        hoveredTile = target
        hoverBecameMergeTarget = false

        guard let target,
              source.item.app != nil,
              target.item.app != nil || target.item.folder != nil
        else { return }

        let workItem = DispatchWorkItem { [weak self, weak source, weak target] in
            guard let self,
                  let source,
                  let target,
                  self.draggingTile === source,
                  self.hoveredTile === target
            else { return }
            self.hoverBecameMergeTarget = true
            target.setMergeHighlighted(true)
        }
        hoverWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.52, execute: workItem)
    }

    private func distance(from point: CGPoint, to frame: CGRect) -> CGFloat {
        hypot(point.x - frame.midX, point.y - frame.midY)
    }

    private func scheduleEdgePageIfNeeded(at locationInPager: CGPoint) {
        let visiblePage = nearestPage()
        let lastPage = max(0, pages.count - 1)
        let destination: Int?

        if locationInPager.x < 56, visiblePage > 0 {
            destination = visiblePage - 1
        } else if locationInPager.x > scrollView.bounds.width - 56, visiblePage < lastPage {
            destination = visiblePage + 1
        } else {
            destination = nil
        }

        guard let destination else {
            edgePageWorkItem?.cancel()
            edgePageWorkItem = nil
            return
        }
        guard edgePageWorkItem == nil else { return }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.draggingTile != nil else { return }
            self.edgePageWorkItem = nil
            self.hoverWorkItem?.cancel()
            self.hoveredTile?.setMergeHighlighted(false)
            self.hoveredTile = nil
            self.hoverBecameMergeTarget = false
            self.cancelPendingReorder()
            if let source = self.draggingTile {
                self.setReorderTarget(
                    nil,
                    on: nil,
                    source: source,
                    showsPreview: false
                )
            }
            self.animate(to: destination)
        }
        edgePageWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.58, execute: workItem)
    }

    private func cancelDragScheduling() {
        hoverWorkItem?.cancel()
        hoverWorkItem = nil
        cancelPendingReorder()
        edgePageWorkItem?.cancel()
        edgePageWorkItem = nil
    }

    private func rebuildPages() {
        guard bounds.width > 0, bounds.height > 0 else { return }

        cancelDragScheduling()
        dragProxy?.removeFromSuperview()
        dragProxy = nil
        draggingTile?.alpha = 1
        draggingTile = nil
        hoveredTile = nil
        dragPageTiles = []
        dragPageFrames = []
        proposedReorderTargetID = nil
        isShowingReorderPreview = false
        documentView.subviews.forEach { $0.removeFromSuperview() }
        documentView.frame = CGRect(
            x: 0,
            y: 0,
            width: CGFloat(max(1, pages.count)) * bounds.width,
            height: bounds.height
        )

        let metrics = LaunchpadGridMetrics(
            size: bounds.size,
            columnCount: columnCount,
            rowCount: rowCount,
            horizontalInset: horizontalInset,
            showsPageIndicator: pages.count > 1
        )

        for (pageIndex, apps) in pages.enumerated() {
            let pageView = LaunchpadPageView()
            pageView.frame = CGRect(
                x: CGFloat(pageIndex) * bounds.width,
                y: 0,
                width: bounds.width,
                height: bounds.height
            )
            pageView.pageIndex = pageIndex
            pageView.dismissAction = dismissAction
            pageView.backgroundColor = .clear

            for (itemIndex, item) in apps.enumerated() {
                let row = itemIndex / columnCount
                let column = itemIndex % columnCount
                guard row < rowCount else { continue }

                let origin = metrics.tileOrigin(row: row, column: column)
                let tile = LaunchpadItemTileView(
                    item: item,
                    style: metrics.tileStyle,
                    openAction: { [weak self] app in self?.openAction?(app) },
                    revealAction: { [weak self] app in self?.revealAction?(app) },
                    openFolderAction: { [weak self] folderID in
                        self?.openFolderAction?(folderID)
                    }
                )
                tile.dragOwner = self
                tile.frame = CGRect(origin: origin, size: metrics.tileStyle.tileSize)
                pageView.addSubview(tile)
            }

            documentView.addSubview(pageView)
        }

        documentView.frame.origin.x = -CGFloat(currentPage) * bounds.width
        displayedOffset = CGFloat(currentPage) * bounds.width
        targetOffset = displayedOffset
        pendingPage = currentPage
        scrollVelocity = 0
        displayLink?.isPaused = true
    }
}
