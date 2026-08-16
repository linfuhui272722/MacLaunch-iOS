import SwiftUI
import UIKit
import Combine
import Metal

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

    // Pre-render the blurred wallpaper once into a UIImage; SwiftUI's
    // .blur modifier is per-frame and causes severe stutter on a large image.
    @State private var blurredImage: UIImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let blurred = blurredImage {
                    Image(uiImage: blurred)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .scaleEffect(1.08)
                        .clipped()
                } else if let wallpaper {
                    Image(uiImage: wallpaper)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .scaleEffect(1.08)
                        .clipped()
                        .onAppear { prerenderBlurred(in: geometry.size) }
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

    private func prerenderBlurred(in size: CGSize) {
        guard blurredImage == nil, let wallpaper, size.width > 0 else { return }
        let scale = UIScreen.main.scale
        let wallpaperCopy = wallpaper
        DispatchQueue.global(qos: .userInitiated).async {
            // Crop-to-fill the wallpaper at the on-screen size, then blur with
            // Core Image once. This replaces SwiftUI's per-frame .blur.
            let target = CGSize(width: size.width * scale, height: size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: target)
            let base = renderer.image { _ in
                let aspect = wallpaperCopy.size.width / max(wallpaperCopy.size.height, 1)
                let targetAspect = target.width / max(target.height, 1)
                var drawRect = CGRect(origin: .zero, size: target)
                if aspect > targetAspect {
                    drawRect.size.width = target.height * aspect
                    drawRect.origin.x = (target.width - drawRect.width) / 2
                } else {
                    drawRect.size.height = target.width / aspect
                    drawRect.origin.y = (target.height - drawRect.height) / 2
                }
                wallpaperCopy.draw(in: drawRect)
            }
            let blurred: UIImage
            if let ci = CIImage(image: base),
               let filter = CIFilter(name: "CIGaussianBlur") {
                filter.setValue(ci, forKey: kCIInputImageKey)
                // Keep blur subtle so the wallpaper stays recognizable.
                filter.setValue(12 * scale, forKey: kCIInputRadiusKey)
                // Use a Metal-backed CIContext. The default CIContext(options:)
                // creates an EAGL/GLContext on this background thread, which
                // corrupted the process and crashed the main thread
                // (SIGSEGV in swift_release_dealloc) on arm64e. Metal does not
                // spin up a GLContext.
                let ciContext: CIContext
                if let device = MTLCreateSystemDefaultDevice() {
                    ciContext = CIContext(mtlDevice: device)
                } else {
                    ciContext = CIContext(options: [.useSoftwareRenderer: true])
                }
                if let out = filter.outputImage?.cropped(to: CGRect(origin: .zero, size: target)),
                   let cg = ciContext.createCGImage(out, from: CGRect(origin: .zero, size: target)) {
                    blurred = UIImage(cgImage: cg)
                } else {
                    blurred = base
                }
            } else {
                blurred = base
            }
            DispatchQueue.main.async {
                self.blurredImage = blurred
            }
        }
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

    private static var cachedSystemWallpaper: UIImage?
    private static var didProbeWallpaper = false
    private static var didLogWallpaperCandidates = false

    private func systemWallpaper() -> UIImage? {
        if let cached = Self.cachedSystemWallpaper { return cached }
        guard settings.useSystemWallpaper else { return nil }

        // Search rootless, real-root, and the iOS 15 systemgroup wallpaper
        // container for the SpringBoard wallpaper. iOS 15 often stores only a
        // lock-screen wallpaper; prefer the JPEG thumbnail (UIImage decodes it
        // natively) over the .cpbitmap private format, since the background is
        // blurred and the thumbnail's lower resolution is invisible.
        let candidates = [
            // JPEG thumbnails — decode reliably, fine behind blur.
            "/var/mobile/Library/SpringBoard/LockBackgroundThumbnail.jpg",
            "/var/mobile/Library/SpringBoard/LockBackgroundThumbnaildark.jpg",
            "/var/jb/var/mobile/Library/SpringBoard/LockBackgroundThumbnail.jpg",
            // Dedicated home-screen wallpaper (rare on iOS 15).
            "/var/mobile/Library/SpringBoard/HomeBackground@2x.png",
            "/var/mobile/Library/SpringBoard/HomeBackground.png",
            "/var/mobile/Library/SpringBoard/HomeBackground.cpbitmap",
            "/var/jb/var/mobile/Library/SpringBoard/HomeBackground@2x.png",
            "/var/jb/var/mobile/Library/SpringBoard/HomeBackground.png",
            "/var/jb/var/mobile/Library/SpringBoard/HomeBackground.cpbitmap",
            // Full lock-screen cpbitmap (private format; raw-decoded).
            "/var/mobile/Library/SpringBoard/LockBackground.cpbitmap",
            "/var/mobile/Library/SpringBoard/OriginalLockBackground.cpbitmap",
            "/var/jb/var/mobile/Library/SpringBoard/LockBackground.cpbitmap",
            "/var/wallpaper/Wallpaper.png",
            "/var/wallpaper/Wallpaper@2x.png",
            // iOS 15+ systemgroup wallpaper container.
            "/var/containers/Shared/SystemGroup/systemgroup.com.apple.wallpaper/Library/Wallpaper/HomeBackground@2x.png",
            "/var/containers/Shared/SystemGroup/systemgroup.com.apple.wallpaper/Library/Wallpaper/HomeBackground.cpbitmap"
        ]
        let logCandidates = !Self.didLogWallpaperCandidates
        Self.didLogWallpaperCandidates = true
        for path in candidates {
            let exists = FileManager.default.fileExists(atPath: path)
            if logCandidates {
                CrashLogger.log("systemWallpaper: \(exists ? "EXISTS" : "missing") \(path)")
            }
            guard exists else { continue }
            if path.hasSuffix(".cpbitmap") {
                if let img = Self.decodeCPBitmap(at: path) {
                    Self.cachedSystemWallpaper = img
                    CrashLogger.log("systemWallpaper: decoded cpbitmap \(path)")
                    return img
                }
                CrashLogger.log("systemWallpaper: failed to decode cpbitmap \(path)")
                continue
            }
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let image = UIImage(data: data) {
                Self.cachedSystemWallpaper = image
                CrashLogger.log("systemWallpaper: decoded \(path)")
                return image
            }
        }
        CrashLogger.log("systemWallpaper: no readable wallpaper candidate found")
        // Probe the filesystem once so the log reveals where iOS 15 keeps the
        // wallpaper on this device.
        if !Self.didProbeWallpaper {
            Self.didProbeWallpaper = true
            Self.probeWallpaperLocations()
        }
        return nil
    }

    private static func probeWallpaperLocations() {
        let fm = FileManager.default
        // Full SystemGroup listing (previous run was truncated) to find the
        // wallpaper container.
        if let entries = try? fm.contentsOfDirectory(atPath: "/var/containers/Shared/SystemGroup") {
            CrashLogger.log("probe: SystemGroup full -> \(entries.joined(separator: ","))")
            for entry in entries where entry.lowercased().contains("wallpaper") {
                let base = "/var/containers/Shared/SystemGroup/\(entry)"
                Self.deepList(base, depth: 3)
            }
        }
        // Also dump the SpringBoard dir fully in case HomeBackground appears.
        if let sb = try? fm.contentsOfDirectory(atPath: "/var/mobile/Library/SpringBoard") {
            CrashLogger.log("probe: SpringBoard full -> \(sb.joined(separator: ","))")
        }
    }

    private static func deepList(_ dir: String, depth: Int) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
        CrashLogger.log("probe: \(dir) -> \(entries.prefix(30).joined(separator: ","))")
        guard depth > 0 else { return }
        for entry in entries {
            let sub = "\(dir)/\(entry)"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: sub, isDirectory: &isDir), isDir.boolValue {
                deepList(sub, depth: depth - 1)
            }
        }
    }

    private static func decodeCPBitmap(at path: String) -> UIImage? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        // Log the header so we can adapt to the on-device cpbitmap layout.
        let head = data.prefix(64).map { String(format: "%02x", $0) }.joined()
        CrashLogger.log("cpbitmap: \(path) size=\(data.count) head=\(head)")

        // UIImage does not understand .cpbitmap; try ImageIO first.
        if let img = UIImage(data: data) { return img }
        if let src = CGImageSourceCreateWithData(data as CFData, nil),
           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            return UIImage(cgImage: cg)
        }

        // cpbitmap: a header followed by premultiplied RGBA8 pixel data.
        // The header layout used by SpringBoard's LockBackground.cpbitmap:
        //   u32 flags, u32 width, u32 height, u32 scale, u32 bytesPerPixel,
        //   u32 rowBytes, ... pixel data begins after a 64-byte header.
        return decodeCPBitmapRaw(data)
    }

    private static func decodeCPBitmapRaw(_ data: Data) -> UIImage? {
        guard data.count > 64 else { return nil }
        // Try a few candidate header offsets/layouts.
        for (wOff, hOff, scaleOff, bppOff, rbOff, dataOff) in [
            (4, 8, 12, 16, 20, 64),
            (8, 12, 16, 20, 24, 64),
            (4, 8, 12, 16, 20, 0x40),
        ] {
            guard data.count > dataOff else { continue }
            let w = Int(data.readU32(at: wOff))
            let h = Int(data.readU32(at: hOff))
            let scale = data.readU32(at: scaleOff)
            let bpp = data.readU32(at: bppOff)
            let rowBytes = Int(data.readU32(at: rbOff))
            guard w > 0, w < 10000, h > 0, h < 10000,
                  bpp == 4, rowBytes >= w * 4,
                  data.count >= dataOff + rowBytes * h else { continue }
            CrashLogger.log("cpbitmap: decode w=\(w) h=\(h) scale=\(scale) bpp=\(bpp) rowBytes=\(rowBytes) dataOff=\(dataOff)")
            let pixels = data.subdata(in: dataOff..<(dataOff + rowBytes * h))
            guard let provider = CGDataProvider(data: pixels as CFData) else { continue }
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let alphaInfo: CGImageAlphaInfo = .premultipliedLast
            guard let cg = CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: rowBytes,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            ) else { continue }
            return UIImage(cgImage: cg, scale: CGFloat(scale > 0 ? scale : 2), orientation: .up)
        }
        CrashLogger.log("cpbitmap: no matching header layout found")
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

private extension Data {
    func readU32(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        return self[offset..<offset+4].withUnsafeBytes { $0.load(as: UInt32.self) }
    }
}
