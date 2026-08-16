import UIKit
import QuartzCore
import SwiftUI

// MARK: - Metrics

struct LaunchpadTileStyle {
    let iconSize: CGFloat
    let titleFontSize: CGFloat
    let titleHeight: CGFloat
    let iconTitleSpacing: CGFloat

    var tileSize: CGSize {
        CGSize(
            width: max(iconSize + 28, iconSize * 1.42),
            height: iconSize + iconTitleSpacing + titleHeight
        )
    }
}

struct LaunchpadGridMetrics {
    let tileStyle: LaunchpadTileStyle
    let horizontalInset: CGFloat
    let columnPitch: CGFloat
    let rowPitch: CGFloat
    let gridStartY: CGFloat

    init(
        size: CGSize,
        columnCount: Int,
        rowCount: Int,
        horizontalInset requestedHorizontalInset: CGFloat,
        showsPageIndicator: Bool,
        topInset: CGFloat = 15,
        bottomInsetOverride: CGFloat? = nil
    ) {
        let columns = max(1, columnCount)
        let rows = max(1, rowCount)
        let horizontalInset = min(
            requestedHorizontalInset,
            max(24, size.width * 0.12)
        )
        let topInset: CGFloat = topInset
        let bottomInset: CGFloat = bottomInsetOverride ?? (showsPageIndicator ? 40 : 15)
        let availableWidth = max(1, size.width - horizontalInset * 2)
        let availableHeight = max(1, size.height - topInset - bottomInset)

        let densityScale = sqrt(35 / CGFloat(columns * rows))
        let densityIconSize = 94 * densityScale
        let widthLimitedIconSize = availableWidth / CGFloat(columns) - 24
        let provisionalFontSize = min(15, max(11, densityIconSize * 0.145))
        let provisionalTitleHeight = provisionalFontSize * 2.4
        let provisionalSpacing = min(11, max(7, densityIconSize * 0.115))
        let heightLimitedIconSize = (
            availableHeight - CGFloat(max(0, rows - 1)) * 6
        ) / CGFloat(rows) - provisionalTitleHeight - provisionalSpacing
        let iconSize = min(
            112,
            max(
                42,
                min(densityIconSize, widthLimitedIconSize, heightLimitedIconSize)
            )
        )
        let titleFontSize = min(15, max(11, iconSize * 0.145))
        let titleHeight = titleFontSize * 2.4
        let iconTitleSpacing = min(11, max(7, iconSize * 0.115))
        let tileStyle = LaunchpadTileStyle(
            iconSize: iconSize,
            titleFontSize: titleFontSize,
            titleHeight: titleHeight,
            iconTitleSpacing: iconTitleSpacing
        )
        let tileHeight = tileStyle.tileSize.height
        let rawRowSpacing = rows > 1
            ? (availableHeight - CGFloat(rows) * tileHeight) / CGFloat(rows - 1)
            : 0
        let rowSpacing = rows > 1 ? min(64, max(6, rawRowSpacing)) : 0
        let contentHeight = CGFloat(rows) * tileHeight
            + CGFloat(max(0, rows - 1)) * rowSpacing

        self.tileStyle = tileStyle
        self.horizontalInset = horizontalInset
        columnPitch = availableWidth / CGFloat(columns)
        rowPitch = tileHeight + rowSpacing
        gridStartY = topInset + max(0, (availableHeight - contentHeight) / 2)
    }

    func tileOrigin(row: Int, column: Int) -> CGPoint {
        CGPoint(
            x: horizontalInset
                + CGFloat(column) * columnPitch
                + (columnPitch - tileStyle.tileSize.width) / 2,
            y: gridStartY + CGFloat(row) * rowPitch
        )
    }

    func slotCenter(row: Int, column: Int) -> CGPoint {
        let origin = tileOrigin(row: row, column: column)
        return CGPoint(
            x: origin.x + tileStyle.tileSize.width / 2,
            y: origin.y + tileStyle.iconSize / 2
        )
    }
}

// MARK: - SwiftUI bridge

struct CoreAnimationPager: UIViewRepresentable {
    let pages: [[LaunchpadItem]]
    let columnCount: Int
    let rowCount: Int
    let horizontalInset: CGFloat
    @Binding var selectedPage: Int
    let openAction: (InstalledApp) -> Void
    let revealAction: (InstalledApp) -> Void
    let openFolderAction: (String) -> Void
    let moveAction: (String, String) -> Void
    let mergeAction: (String, String) -> Void
    let allowsEditing: Bool
    let dismissAction: () -> Void

    func makeUIView(context: Context) -> LaunchpadPagingView {
        LaunchpadPagingView()
    }

    func updateUIView(_ view: LaunchpadPagingView, context: Context) {
        view.pageDidChange = { page in
            if selectedPage != page {
                selectedPage = page
            }
        }
        view.update(
            pages: pages,
            columnCount: columnCount,
            rowCount: rowCount,
            horizontalInset: horizontalInset,
            openAction: openAction,
            revealAction: revealAction,
            openFolderAction: openFolderAction,
            moveAction: moveAction,
            mergeAction: mergeAction,
            allowsEditing: allowsEditing,
            dismissAction: dismissAction
        )
        view.setPage(selectedPage, animated: true)
    }
}
