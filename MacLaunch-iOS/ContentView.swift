import SwiftUI
import UIKit
import Combine

// MARK: - Screen / safe area metrics (Dock-equivalent avoidance on iPadOS)

@MainActor
final class ScreenDockMetrics: ObservableObject {
    @Published private(set) var bottomInset: CGFloat = 0
    @Published private(set) var topInset: CGFloat = 0

    func update(topInset: CGFloat, bottomInset: CGFloat) {
        self.topInset = topInset
        self.bottomInset = max(0, bottomInset)
    }

    func refresh(from view: UIView) {
        let safe = view.safeAreaInsets
        update(topInset: safe.top, bottomInset: safe.bottom)
    }
}

// MARK: - Coordinate spaces & preference keys

private enum LaunchpadRootCoordinateSpace {
    static let name = "launchpad-root"
}

private enum FolderCoordinateSpace {
    static let name = "launchpad-folder-overlay"
}

private struct MainPagerFramePreferenceKey: PreferenceKey {
    static let defaultValue = CGRect.zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 0, next.height > 0 {
            value = next
        }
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

// MARK: - Visual effect view wrapper

private struct BlurEffectView: UIViewRepresentable {
    let style: UIBlurEffect.Style

    func makeUIView(context: Context) -> UIVisualEffectView {
        UIVisualEffectView(effect: UIBlurEffect(style: style))
    }

    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {
        uiView.effect = UIBlurEffect(style: style)
    }
}

// MARK: - Wallpaper background

private struct DesktopWallpaperView: View {
    let wallpaper: UIImage?
    let useSystemWallpaper: Bool

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let wallpaper {
                    Image(uiImage: wallpaper)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .scaleEffect(1.08)
                        .blur(radius: 30, opaque: true)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [
                            Color(red: 0.05, green: 0.12, blue: 0.1),
                            Color(red: 0.12, green: 0.2, blue: 0.08),
                            Color(red: 0.03, green: 0.06, blue: 0.05)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }

                Color.black.opacity(0.4)

                LinearGradient(
                    colors: [
                        .black.opacity(0.16),
                        .clear,
                        .black.opacity(0.34)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }
}

// MARK: - Safe area reader

private struct SafeAreaReader: UIViewRepresentable {
    let onUpdate: (CGFloat, CGFloat) -> Void

    func makeUIView(context: Context) -> SafeAreaObservingView {
        SafeAreaObservingView { top, bottom in
            DispatchQueue.main.async {
                context.coordinator.onUpdate(top, bottom)
            }
        }
    }

    func updateUIView(_ uiView: SafeAreaObservingView, context: Context) {
        context.coordinator.onUpdate = onUpdate
        uiView.report()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onUpdate: onUpdate) }

    final class Coordinator {
        var onUpdate: (CGFloat, CGFloat) -> Void
        init(onUpdate: @escaping (CGFloat, CGFloat) -> Void) {
            self.onUpdate = onUpdate
        }
    }

    final class SafeAreaObservingView: UIView {
        let handler: (CGFloat, CGFloat) -> Void

        init(handler: @escaping (CGFloat, CGFloat) -> Void) {
            self.handler = handler
            super.init(frame: .zero)
            backgroundColor = .clear
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) {
            fatalError()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        func report() {
            handler(safeAreaInsets.top, safeAreaInsets.bottom)
        }
    }
}

// MARK: - Main content view

struct ContentView: View {
    @StateObject private var settings: LauncherSettings
    @StateObject private var library: AppLibrary
    @StateObject private var layoutStore: LaunchpadLayoutStore
    @StateObject private var screenDockMetrics: ScreenDockMetrics
    @State private var searchText = ""
    @State private var hasAppeared = false
    @State private var currentPage = 0
    @State private var showsSettings = false
    @State private var openedFolderID: String?
    @State private var mainPagerFrame = CGRect.zero
    @FocusState private var isSearchFocused: Bool

    init() {
        CrashLogger.trace("ContentView.init start")
        let settings = LauncherSettings()
        CrashLogger.trace("ContentView: folders=\(settings.applicationFolderPaths)")
        let library = AppLibrary(folders: settings.applicationFolders)
        CrashLogger.trace("ContentView: library loaded \(library.apps.count) apps")
        let layoutStore = LaunchpadLayoutStore()
        layoutStore.reconcile(apps: library.apps)
        _settings = StateObject(wrappedValue: settings)
        _library = StateObject(wrappedValue: library)
        _layoutStore = StateObject(wrappedValue: layoutStore)
        _screenDockMetrics = StateObject(wrappedValue: ScreenDockMetrics())
        CrashLogger.trace("ContentView.init done")
    }

    private var filteredItems: [LaunchpadItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return layoutStore.items
        }

        return layoutStore.items.filter { item in
            if item.name.localizedCaseInsensitiveContains(query) {
                return true
            }
            return item.folder?.apps.contains {
                $0.name.localizedCaseInsensitiveContains(query)
            } == true
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                DesktopWallpaperView(
                    wallpaper: settings.wallpaperImage ?? systemWallpaper(),
                    useSystemWallpaper: settings.useSystemWallpaper
                )
                .contentShape(Rectangle())
                .onTapGesture(perform: dismissLauncher)

                VStack(spacing: 0) {
                    searchBar
                        .padding(.top, max(16, screenDockMetrics.topInset + 24))
                        .padding(.bottom, 32)

                    if library.isLoading {
                        loadingView
                    } else if filteredItems.isEmpty {
                        emptyView
                    } else {
                        appGrid(width: geometry.size.width, height: geometry.size.height)
                    }
                }
                .opacity(hasAppeared ? 1 : 0)
                .scaleEffect(hasAppeared ? 1 : 0.985)
                .offset(y: hasAppeared ? 0 : 10)

                if let openedFolderID,
                   layoutStore.folder(withID: openedFolderID) != nil {
                    FolderOverlay(
                        folderID: openedFolderID,
                        layoutStore: layoutStore,
                        openAction: openAppFromFolder,
                        closeAction: closeFolder,
                        dropIndexAction: mainDropIndex
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                SafeAreaReader { top, bottom in
                    screenDockMetrics.update(topInset: top, bottomInset: bottom)
                }
                .frame(width: 0, height: 0)
            }
        }
        .coordinateSpace(name: LaunchpadRootCoordinateSpace.name)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onAppear {
            withAnimation(.easeOut(duration: 0.36)) {
                hasAppeared = true
            }
        }
        .onChange(of: searchText) { _ in
            currentPage = 0
        }
        .onChange(of: settings.applicationFolderPaths) { _ in
            currentPage = 0
            library.reload(folders: settings.applicationFolders)
        }
        .onReceive(library.$apps) { apps in
            layoutStore.reconcile(apps: apps)
            if let openedFolderID,
               layoutStore.folder(withID: openedFolderID) == nil {
                self.openedFolderID = nil
            }
        }
        .onPreferenceChange(MainPagerFramePreferenceKey.self) {
            mainPagerFrame = $0
        }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            searchField

            Button {
                isSearchFocused = false
                showsSettings.toggle()
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .frame(width: 42, height: 42)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(
                .ultraThinMaterial,
                in: RoundedRectangle(cornerRadius: 15, style: .continuous)
            )
            .background {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(.black.opacity(0.16))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(.white.opacity(0.2), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.2), radius: 14, y: 5)
            .popover(isPresented: $showsSettings, arrowEdge: .bottom) {
                LauncherSettingsView(
                    settings: settings,
                    isPresented: $showsSettings
                )
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.82))

            TextField("搜索应用", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .focused($isSearchFocused)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .scale))
            }
        }
        .padding(.horizontal, 15)
        .frame(width: 286, height: 42)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .background {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(.black.opacity(0.16))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(.white.opacity(0.2), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.2), radius: 14, y: 5)
        .animation(.easeOut(duration: 0.16), value: searchText.isEmpty)
    }

    private var loadingView: some View {
        VStack(spacing: 13) {
            ProgressView()
                .controlSize(.large)
            Text("正在查找应用…")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 30, weight: .light))
            Text("没有找到应用")
                .font(.system(size: 16, weight: .semibold))
            Text("请尝试其他关键词")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.65))
        }
        .foregroundStyle(.white.opacity(0.9))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(perform: dismissLauncher)
    }

    private func appGrid(width: CGFloat, height: CGFloat) -> some View {
        let columnCount = settings.columnCount
        let rowCount = settings.rowCount
        let pageSize = columnCount * rowCount
        let pages = filteredItems.chunked(into: pageSize)
        let horizontalInset = max(56, width * 0.075)

        return CoreAnimationPager(
            pages: pages,
            columnCount: columnCount,
            rowCount: rowCount,
            horizontalInset: horizontalInset,
            selectedPage: $currentPage,
            openAction: openApp,
            revealAction: revealInFinder,
            openFolderAction: openFolder,
            moveAction: layoutStore.move,
            mergeAction: layoutStore.merge,
            allowsEditing: searchText.isEmpty,
            dismissAction: dismissLauncher
        )
        .background {
            GeometryReader { pagerGeometry in
                Color.clear.preference(
                    key: MainPagerFramePreferenceKey.self,
                    value: pagerGeometry.frame(
                        in: .named(LaunchpadRootCoordinateSpace.name)
                    )
                )
            }
        }
        .overlay(alignment: .bottom) {
            if pages.count > 1 {
                HStack(spacing: 9) {
                    ForEach(pages.indices, id: \.self) { page in
                        Button {
                            selectPage(page)
                        } label: {
                            Circle()
                                .fill(.white.opacity(currentPage == page ? 0.95 : 0.3))
                                .frame(width: 8, height: 8)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .fixedSize()
                .padding(.bottom, 4)
            }
        }
        .padding(.bottom, max(32, screenDockMetrics.bottomInset + 44))
        .onChange(of: pages.count) { _ in
            let lastPage = max(0, pages.count - 1)
            currentPage = min(currentPage, lastPage)
        }
    }

    private func selectPage(_ page: Int) {
        guard page != currentPage else { return }
        currentPage = page
    }

    private func mainDropIndex(at location: CGPoint) -> Int {
        guard mainPagerFrame.width > 0, mainPagerFrame.height > 0 else {
            return layoutStore.items.count
        }

        let columns = settings.columnCount
        let rows = settings.rowCount
        let pageSize = columns * rows
        let pageCount = max(1, (filteredItems.count + pageSize - 1) / pageSize)
        let horizontalInset = max(56, mainPagerFrame.width * 0.075)
        let metrics = LaunchpadGridMetrics(
            size: mainPagerFrame.size,
            columnCount: columns,
            rowCount: rows,
            horizontalInset: horizontalInset,
            showsPageIndicator: pageCount > 1
        )
        let localPoint = CGPoint(
            x: location.x - mainPagerFrame.minX,
            y: location.y - mainPagerFrame.minY
        )

        var closestSlot = 0
        var closestDistance = CGFloat.greatestFiniteMagnitude
        for row in 0..<rows {
            for column in 0..<columns {
                let slot = row * columns + column
                let center = metrics.slotCenter(row: row, column: column)
                let candidateDistance = hypot(
                    localPoint.x - center.x,
                    localPoint.y - center.y
                )
                if candidateDistance < closestDistance {
                    closestDistance = candidateDistance
                    closestSlot = slot
                }
            }
        }

        let pageStart = min(currentPage * pageSize, filteredItems.count)
        let pageItems = Array(
            filteredItems.dropFirst(pageStart).prefix(pageSize)
        )

        if pageItems.indices.contains(closestSlot),
           let targetIndex = layoutStore.items.firstIndex(
               where: { $0.id == pageItems[closestSlot].id }
           ) {
            return targetIndex
        }

        if let lastItem = pageItems.last,
           let lastIndex = layoutStore.items.firstIndex(where: { $0.id == lastItem.id }) {
            return lastIndex + 1
        }

        return layoutStore.items.count
    }

    private func dismissLauncher() {
        isSearchFocused = false
        openedFolderID = nil
        LauncherWindowController.shared.hide()
    }

    private func openFolder(_ folderID: String) {
        isSearchFocused = false
        withAnimation(.easeOut(duration: 0.2)) {
            openedFolderID = folderID
        }
    }

    private func closeFolder() {
        withAnimation(.easeOut(duration: 0.18)) {
            openedFolderID = nil
        }
    }

    private func openApp(_ app: InstalledApp) {
        LauncherWindowController.shared.hide()
        AppLauncher.open(app) { success in
            if !success {
                LauncherWindowController.shared.show()
            }
        }
    }

    private func openAppFromFolder(_ app: InstalledApp) {
        openedFolderID = nil
        openApp(app)
    }

    private func revealInFinder(_ app: InstalledApp) {
        AppLauncher.revealInSystemApp(app)
    }

    private func systemWallpaper() -> UIImage? {
        guard settings.useSystemWallpaper else { return nil }
        // Jailbroken/TrollStore: read the SpringBoard home wallpaper image.
        let candidates = [
            "/var/mobile/Library/SpringBoard/HomeBackground@2x.png",
            "/var/mobile/Library/SpringBoard/HomeBackground.png",
            "/var/mobile/Library/SpringBoard/HomeBackground.cpbitmap",
            "/var/wallpaper/Wallpaper.png",
            "/var/mobile/Library/SpringBoard/Wallpaper.png"
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            if path.hasSuffix(".cpbitmap") {
                // cpbitmap is a private format; skip if we cannot decode it.
                continue
            }
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let image = UIImage(data: data) {
                return image
            }
        }
        return nil
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [] }
        return stride(from: 0, to: count, by: size).map { start in
            Array(self[start..<Swift.min(start + size, count)])
        }
    }
}
