import UIKit
import SwiftUI
import Combine

enum LauncherIconChoice: String, CaseIterable, Identifiable {
    case softColor
    case minimal
    case glass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .softColor: return "柔彩"
        case .minimal: return "极简"
        case .glass: return "玻璃"
        }
    }

    var assetName: String {
        switch self {
        case .softColor: return "LauncherIconSoftColor"
        case .minimal: return "LauncherIconMinimal"
        case .glass: return "LauncherIconGlass"
        }
    }

    var image: UIImage? {
        UIImage(named: assetName)
    }

    func apply() {
        // No-op at the platform level. setAlternateIconName(_:)/setAlternateIconName(nil)
        // triggers the intrusive "You have updated MacLaunch's icon" system alert
        // on every call (including during launch), and the alternate-icon assets
        // are not declared in Info.plist anyway, so a runtime swap is not
        // possible. The chosen icon is purely an in-app preference.
    }
}

@MainActor
final class LauncherSettings: ObservableObject {
    static let defaultApplicationFolders = [
        "/private/var/containers/Bundle/Application",
        "/var/jb/Applications"
    ]

    @Published var applicationFolderPaths: [String] {
        didSet {
            defaults.set(applicationFolderPaths, forKey: Keys.applicationFolderPaths)
        }
    }

    @Published var rowCount: Int {
        didSet {
            let value = min(max(rowCount, 3), 6)
            if rowCount != value {
                rowCount = value
                return
            }
            defaults.set(rowCount, forKey: Keys.rowCount)
        }
    }

    @Published var columnCount: Int {
        didSet {
            let value = min(max(columnCount, 4), 8)
            if columnCount != value {
                columnCount = value
                return
            }
            defaults.set(columnCount, forKey: Keys.columnCount)
        }
    }

    @Published var appIconChoice: LauncherIconChoice {
        didSet {
            defaults.set(appIconChoice.rawValue, forKey: Keys.appIconChoice)
            appIconChoice.apply()
        }
    }

    @Published var wallpaperImageData: Data? {
        didSet {
            if let wallpaperImageData {
                let url = wallpaperFileURL
                try? wallpaperImageData.write(to: url, options: .atomic)
                defaults.set(true, forKey: Keys.hasCustomWallpaper)
            } else {
                try? FileManager.default.removeItem(at: wallpaperFileURL)
                defaults.set(false, forKey: Keys.hasCustomWallpaper)
            }
            cachedWallpaperImage = nil
        }
    }

    @Published var useSystemWallpaper: Bool {
        didSet {
            defaults.set(useSystemWallpaper, forKey: Keys.useSystemWallpaper)
        }
    }

    var applicationFolders: [URL] {
        applicationFolderPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    // Decoded once and cached to avoid re-decoding a large image on every
    // SwiftUI redraw (which caused severe stutter).
    private var cachedWallpaperImage: UIImage?

    var wallpaperImage: UIImage? {
        if let cached = cachedWallpaperImage { return cached }
        if let wallpaperImageData,
           let image = UIImage(data: wallpaperImageData) {
            cachedWallpaperImage = image
            return image
        }
        return nil
    }

    private let defaults: UserDefaults
    private var cancellables = Set<AnyCancellable>()

    private var wallpaperFileURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return dir.appendingPathComponent("launcher-wallpaper.png", isDirectory: false)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let savedFolders = defaults.stringArray(forKey: Keys.applicationFolderPaths)
        applicationFolderPaths = savedFolders?.isEmpty == false
            ? savedFolders!
            : Self.defaultApplicationFolders

        let savedRows = defaults.integer(forKey: Keys.rowCount)
        rowCount = savedRows == 0 ? 5 : min(max(savedRows, 3), 6)

        let savedColumns = defaults.integer(forKey: Keys.columnCount)
        columnCount = savedColumns == 0 ? 7 : min(max(savedColumns, 4), 8)

        let savedIconChoice = defaults.string(forKey: Keys.appIconChoice)
            .flatMap(LauncherIconChoice.init(rawValue:))
        appIconChoice = savedIconChoice ?? .glass

        useSystemWallpaper = defaults.object(forKey: Keys.useSystemWallpaper) as? Bool ?? true

        if defaults.bool(forKey: Keys.hasCustomWallpaper),
           let data = try? Data(contentsOf: wallpaperFileURL) {
            wallpaperImageData = data
        } else {
            wallpaperImageData = nil
        }

        appIconChoice.apply()
    }

    func addApplicationFolders(_ urls: [URL]) {
        var paths = applicationFolderPaths
        var knownPaths = Set(paths)

        for url in urls {
            let path = url.standardizedFileURL.path
            if knownPaths.insert(path).inserted {
                paths.append(path)
            }
        }

        applicationFolderPaths = paths
    }

    func removeApplicationFolder(_ path: String) {
        applicationFolderPaths.removeAll { $0 == path }
    }

    func restoreDefaultFolders() {
        applicationFolderPaths = Self.defaultApplicationFolders
    }

    private enum Keys {
        static let applicationFolderPaths = "launcher.applicationFolderPaths"
        static let rowCount = "launcher.gridRows"
        static let columnCount = "launcher.gridColumns"
        static let appIconChoice = "launcher.appIconChoice"
        static let hasCustomWallpaper = "launcher.hasCustomWallpaper"
        static let useSystemWallpaper = "launcher.useSystemWallpaper"
    }
}
