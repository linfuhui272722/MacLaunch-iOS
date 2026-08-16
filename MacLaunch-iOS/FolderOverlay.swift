import SwiftUI
import UIKit

private struct FolderVisualEffectView: UIViewRepresentable {
    let style: UIBlurEffect.Style

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        return view
    }

    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {
        uiView.effect = UIBlurEffect(style: style)
    }
}

private struct FolderMetrics {
    let columns: [GridItem]
    let panelFrame: CGRect
}

private struct FolderAppTile: View {
    let app: InstalledApp
    let isDragging: Bool
    let openAction: () -> Void
    let revealAction: () -> Void
    let dragChanged: (CGPoint) -> Void
    let dragEnded: (CGPoint) -> Void

    var body: some View {
        VStack(spacing: 11) {
            Image(uiImage: app.icon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 94, height: 94)
                .shadow(color: .black.opacity(0.32), radius: 8, y: 5)

            Text(app.name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.97))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(width: 132, height: 34, alignment: .top)
                .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
        }
        .frame(width: 138, height: 139, alignment: .top)
        .contentShape(Rectangle())
        .opacity(isDragging ? 0.12 : 1)
        .scaleEffect(isDragging ? 0.96 : 1)
        .animation(.easeOut(duration: 0.12), value: isDragging)
        .onTapGesture(perform: openAction)
        .gesture(
            DragGesture(
                minimumDistance: 6,
                coordinateSpace: .named(FolderCoordinateSpace.name)
            )
            .onChanged { dragChanged($0.location) }
            .onEnded { dragEnded($0.location) }
        )
        .contextMenu {
            Button("打开", action: openAction)
            Button("在系统中显示", action: revealAction)
        }
    }
}

private struct FolderDragPreview: View {
    let app: InstalledApp

    var body: some View {
        VStack(spacing: 10) {
            Image(uiImage: app.icon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 100, height: 100)
                .shadow(color: .black.opacity(0.45), radius: 12, y: 7)

            Text(app.name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(width: 138)
                .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
        }
        .scaleEffect(1.06)
    }
}

private enum FolderCoordinateSpace {
    static let name = "launchpad-folder-overlay"
}

struct FolderOverlay: View {
    let folderID: String
    @ObservedObject var layoutStore: LaunchpadLayoutStore
    let openAction: (InstalledApp) -> Void
    let closeAction: () -> Void
    let dropIndexAction: (CGPoint) -> Int
    @State private var draftName = ""
    @State private var draggingAppID: String?
    @State private var dragLocation = CGPoint.zero
    @State private var previewAppIDs: [String] = []
    @State private var folderItemFrames: [String: CGRect] = [:]
    @State private var folderReorderTargetID: String?
    @State private var hasExitedFolder = false

    var body: some View {
        if let folder = layoutStore.folder(withID: folderID) {
            GeometryReader { geometry in
                let metrics = folderMetrics(in: geometry.size, appCount: folder.apps.count)

                ZStack {
                    ZStack {
                        FolderVisualEffectView(style: .systemUltraThinMaterial)
                            .opacity(0.5)

                        Color.black.opacity(0.2)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(perform: closeAction)
                    .opacity(hasExitedFolder ? 0 : 1)

                    VStack(spacing: 18) {
                        TextField("文件夹名称", text: $draftName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.97))
                            .multilineTextAlignment(.center)
                            .frame(width: 360, height: 30)
                            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                            .onSubmit(commitName)

                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVGrid(columns: metrics.columns, spacing: 22) {
                                ForEach(displayedApps(in: folder)) { app in
                                    FolderAppTile(
                                        app: app,
                                        isDragging: draggingAppID == app.id,
                                        openAction: { openAction(app) },
                                        revealAction: {
                                            AppLauncher.revealInSystemApp(app)
                                        },
                                        dragChanged: { location in
                                            updateFolderDrag(
                                                app,
                                                at: location,
                                                folder: folder,
                                                panelFrame: metrics.panelFrame
                                            )
                                        },
                                        dragEnded: { location in
                                            finishDragging(
                                                app,
                                                at: location,
                                                panelFrame: metrics.panelFrame
                                            )
                                        }
                                    )
                                    .zIndex(draggingAppID == app.id ? 2 : 0)
                                    .background {
                                        GeometryReader { itemGeometry in
                                            Color.clear.preference(
                                                key: FolderItemFramePreferenceKey.self,
                                                value: [
                                                    app.id: itemGeometry.frame(
                                                        in: .named(FolderCoordinateSpace.name)
                                                    )
                                                ]
                                            )
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 32)
                            .padding(.vertical, 6)
                        }
                    }
                    .padding(.top, 22)
                    .padding(.bottom, 24)
                    .frame(width: metrics.panelFrame.width, height: metrics.panelFrame.height)
                    .background {
                        ZStack {
                            FolderVisualEffectView(style: .systemMaterial)

                            LinearGradient(
                                colors: [
                                    .white.opacity(0.16),
                                    .white.opacity(0.055),
                                    .black.opacity(0.1)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                        .clipShape(
                            RoundedRectangle(cornerRadius: 30, style: .continuous)
                        )
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 30, style: .continuous)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.38), radius: 42, y: 18)
                    .contentShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                    .position(x: metrics.panelFrame.midX, y: metrics.panelFrame.midY)
                    .onTapGesture { }
                    .opacity(hasExitedFolder ? 0 : 1)

                    if let draggingApp = folder.apps.first(where: { $0.id == draggingAppID }) {
                        FolderDragPreview(app: draggingApp)
                            .position(dragLocation)
                            .allowsHitTesting(false)
                            .zIndex(100)
                    }
                }
                .coordinateSpace(name: FolderCoordinateSpace.name)
                .onPreferenceChange(FolderItemFramePreferenceKey.self) {
                    folderItemFrames = $0
                }
            }
            .ignoresSafeArea()
            .zIndex(20)
            .onAppear {
                draftName = folder.name
                previewAppIDs = folder.apps.map(\.id)
                hasExitedFolder = false
            }
            .onChange(of: folder.name) { newValue in
                draftName = newValue
            }
            .onChange(of: folder.apps.map(\.id)) { appIDs in
                guard draggingAppID == nil else { return }
                previewAppIDs = appIDs
            }
        }
    }

    private func displayedApps(in folder: LaunchpadFolder) -> [InstalledApp] {
        guard !previewAppIDs.isEmpty else { return folder.apps }
        let appsByID = Dictionary(uniqueKeysWithValues: folder.apps.map { ($0.id, $0) })
        var insertedIDs = Set<String>()
        var result = previewAppIDs.compactMap { appID -> InstalledApp? in
            guard insertedIDs.insert(appID).inserted else { return nil }
            return appsByID[appID]
        }
        result.append(contentsOf: folder.apps.filter { insertedIDs.insert($0.id).inserted })
        return result
    }

    private func updateFolderDrag(
        _ app: InstalledApp,
        at location: CGPoint,
        folder: LaunchpadFolder,
        panelFrame: CGRect
    ) {
        draggingAppID = app.id
        dragLocation = location

        if !panelFrame.contains(location) {
            guard !hasExitedFolder else { return }
            folderReorderTargetID = nil
            withAnimation(.easeOut(duration: 0.16)) {
                hasExitedFolder = true
            }
            return
        }

        guard !hasExitedFolder else { return }

        if previewAppIDs.isEmpty {
            previewAppIDs = folder.apps.map(\.id)
        }

        let candidates = folderItemFrames.filter { $0.key != app.id }
        let directTarget = candidates.first { $0.value.insetBy(dx: 10, dy: 14).contains(location) }
        let target = directTarget ?? candidates.min { first, second in
            hypot(location.x - first.value.midX, location.y - first.value.midY)
                < hypot(location.x - second.value.midX, location.y - second.value.midY)
        }
        guard let target,
              hypot(location.x - target.value.midX, location.y - target.value.midY) < 105,
              folderReorderTargetID != target.key,
              let sourceIndex = previewAppIDs.firstIndex(of: app.id),
              let targetIndex = previewAppIDs.firstIndex(of: target.key)
        else { return }

        folderReorderTargetID = target.key
        var reorderedIDs = previewAppIDs
        let sourceID = reorderedIDs.remove(at: sourceIndex)
        reorderedIDs.insert(sourceID, at: min(targetIndex, reorderedIDs.count))

        withAnimation(.easeOut(duration: 0.17)) {
            previewAppIDs = reorderedIDs
        }
    }

    private func folderMetrics(in size: CGSize, appCount: Int) -> FolderMetrics {
        let maximumColumns = min(7, max(4, Int((size.width - 150) / 150)))
        let visibleColumns = min(maximumColumns, max(4, appCount))
        let columns = Array(
            repeating: GridItem(.fixed(138), spacing: 20),
            count: visibleColumns
        )
        let contentWidth = CGFloat(visibleColumns) * 138
            + CGFloat(max(0, visibleColumns - 1)) * 20
        let panelWidth = min(size.width - 96, max(680, contentWidth + 76))
        let rows = max(1, Int(ceil(Double(appCount) / Double(visibleColumns))))
        let panelHeight = min(size.height - 132, max(276, 100 + CGFloat(rows) * 154))
        let panelFrame = CGRect(
            x: (size.width - panelWidth) / 2,
            y: (size.height - panelHeight) / 2 - 8,
            width: panelWidth,
            height: panelHeight
        )
        return FolderMetrics(columns: columns, panelFrame: panelFrame)
    }

    private func finishDragging(
        _ app: InstalledApp,
        at location: CGPoint,
        panelFrame: CGRect
    ) {
        let droppedOutside = hasExitedFolder || !panelFrame.contains(location)
        if !droppedOutside {
            layoutStore.reorderApps(inFolder: folderID, orderedAppIDs: previewAppIDs)
        }

        withAnimation(.easeOut(duration: 0.15)) {
            draggingAppID = nil
        }
        folderReorderTargetID = nil

        guard droppedOutside else { return }

        let destinationIndex = dropIndexAction(location)
        _ = layoutStore.moveApp(
            app.id,
            outOfFolder: folderID,
            to: destinationIndex
        )
        closeAction()
    }

    private func commitName() {
        layoutStore.renameFolder(folderID, to: draftName)
        draftName = layoutStore.folder(withID: folderID)?.name ?? draftName
    }
}

private struct FolderItemFramePreferenceKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]

    static func reduce(
        value: inout [String: CGRect],
        nextValue: () -> [String: CGRect]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}
