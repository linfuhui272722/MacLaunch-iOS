import UIKit
import Combine

struct InstalledApp: Identifiable {
    let name: String
    let url: URL
    let bundleIdentifier: String?
    let icon: UIImage

    var id: String {
        // Avoid url.standardizedFileURL here: that triggers a stat() syscall
        // per access, which raced with background Core Image rendering and
        // crashed (SIGSEGV address-size fault on arm64e). The path is already
        // resolved/standardized at discovery time.
        url.path
    }
}

@MainActor
final class AppLibrary: ObservableObject {
    @Published private(set) var apps: [InstalledApp] = []
    @Published private(set) var isLoading = false
    private var scanFolders: [URL]

    init(folders: [URL]) {
        scanFolders = folders
        reload()
    }

    func reload(folders: [URL]? = nil) {
        if let folders {
            scanFolders = folders
        }
        isLoading = true
        CrashLogger.trace("AppLibrary.reload: scanning \(scanFolders.map(\.path))")

        var discoveredApps: [InstalledApp] = []
        var discoveredPaths = Set<String>()

        let urls = Self.applicationURLs(in: scanFolders)
        CrashLogger.trace("AppLibrary.reload: found \(urls.count) candidate .app bundles")
        for url in urls {
            let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
            let path = resolvedURL.path
            guard discoveredPaths.insert(path).inserted else {
                continue
            }

            let bundle = Bundle(url: resolvedURL)
            let name = Self.localizedApplicationName(for: resolvedURL, bundle: bundle)
            let bundleIdentifier = bundle?.bundleIdentifier
            let icon = Self.applicationIcon(for: resolvedURL, bundle: bundle)

            discoveredApps.append(
                InstalledApp(
                    name: name,
                    url: resolvedURL,
                    bundleIdentifier: bundleIdentifier,
                    icon: icon
                )
            )
        }

        // Stable sort: primary by name, secondary by path so apps with the
        // same display name don't shuffle between launches (Swift's sort is
        // not guaranteed stable).
        apps = discoveredApps.sorted { a, b in
            let cmp = a.name.localizedStandardCompare(b.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return a.id < b.id
        }
        isLoading = false
    }

    private static func applicationURLs(in folders: [URL]) -> [URL] {
        var pendingFolders = folders
        var visitedFolders = Set<String>()
        var applications: [URL] = []

        while let folder = pendingFolders.popLast() {
            let resolvedFolder = folder.resolvingSymlinksInPath().standardizedFileURL
            guard visitedFolders.insert(resolvedFolder.path).inserted,
                  FileManager.default.fileExists(atPath: resolvedFolder.path),
                  let children = try? FileManager.default.contentsOfDirectory(
                    at: resolvedFolder,
                    includingPropertiesForKeys: nil,
                    options: []
                  )
            else {
                continue
            }

            for child in children {
                guard !child.lastPathComponent.hasPrefix(".") else { continue }

                if child.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                    let resolvedApplication = child.resolvingSymlinksInPath()
                    if FileManager.default.fileExists(atPath: resolvedApplication.path) {
                        applications.append(resolvedApplication)
                    }
                    continue
                }

                guard FileManager.default.fileExists(atPath: child.path),
                      let isDirValue = try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory,
                      isDirValue == true
                else {
                    continue
                }

                // Skip nested packages (PreferencePanes etc.) but recurse real directories.
                pendingFolders.append(child)
            }
        }

        return applications
    }

    private static func localizedApplicationName(for url: URL, bundle: Bundle?) -> String {
        if let bundle {
            if let loctableURL = bundle.url(
                forResource: "InfoPlist",
                withExtension: "loctable"
            ),
            let loctableData = try? Data(contentsOf: loctableURL),
            let propertyList = try? PropertyListSerialization.propertyList(
                from: loctableData,
                options: [],
                format: nil
            ),
            let localizedTables = propertyList as? [String: Any] {
                let availableLocalizations = Array(localizedTables.keys)

                for localization in preferredLocalizations(from: availableLocalizations) {
                    guard let localizedInfo = localizedTables[localization] as? [String: Any]
                    else {
                        continue
                    }

                    if let name = applicationName(in: localizedInfo) {
                        return name
                    }
                }
            }

            let preferredLocalizations = Bundle.preferredLocalizations(
                from: bundle.localizations,
                forPreferences: Locale.preferredLanguages
            )

            for localization in preferredLocalizations {
                guard let stringsURL = bundle.url(
                    forResource: "InfoPlist",
                    withExtension: "strings",
                    subdirectory: nil,
                    localization: localization
                ),
                let stringsData = try? Data(contentsOf: stringsURL),
                let propertyList = try? PropertyListSerialization.propertyList(
                    from: stringsData,
                    options: [],
                    format: nil
                ),
                let localizedInfo = propertyList as? [String: Any]
                else {
                    continue
                }

                if let name = applicationName(in: localizedInfo) {
                    return name
                }
            }
        }

        let fileManagerName = FileManager.default.displayName(atPath: url.path)
        if !fileManagerName.isEmpty {
            return (fileManagerName as NSString).deletingPathExtension
        }

        return bundle?.localizedInfoDictionary?["CFBundleDisplayName"] as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
    }

    private static func applicationName(in localizedInfo: [String: Any]) -> String? {
        if let displayName = localizedInfo["CFBundleDisplayName"] as? String,
           !displayName.isEmpty {
            return displayName
        }

        if let bundleName = localizedInfo["CFBundleName"] as? String,
           !bundleName.isEmpty {
            return bundleName
        }

        return nil
    }

    private static func preferredLocalizations(from availableLocalizations: [String]) -> [String] {
        var result: [String] = []

        func append(_ localization: String?) {
            guard let localization, !result.contains(localization) else { return }
            result.append(localization)
        }

        let normalizedAvailable = Dictionary(
            uniqueKeysWithValues: availableLocalizations.map {
                ($0.replacingOccurrences(of: "-", with: "_").lowercased(), $0)
            }
        )

        for preferredLanguage in Locale.preferredLanguages {
            let normalized = preferredLanguage
                .replacingOccurrences(of: "-", with: "_")
                .lowercased()
            let components = normalized.split(separator: "_").map(String.init)
            guard let language = components.first else { continue }

            append(normalizedAvailable[normalized])

            if language == "zh" {
                let isTraditional = components.contains("hant")
                    || components.contains("tw")
                    || components.contains("hk")
                    || components.contains("mo")

                if isTraditional {
                    if components.contains("hk") || components.contains("mo") {
                        append(normalizedAvailable["zh_hk"])
                    }
                    append(normalizedAvailable["zh_tw"])
                    append(normalizedAvailable["zh_hant"])
                } else {
                    append(normalizedAvailable["zh_cn"])
                    append(normalizedAvailable["zh_hans"])
                }
            }

            append(normalizedAvailable[language])

            for localization in availableLocalizations where localization
                .replacingOccurrences(of: "-", with: "_")
                .lowercased()
                .hasPrefix(language + "_") {
                append(localization)
            }
        }

        for localization in Bundle.preferredLocalizations(
            from: availableLocalizations,
            forPreferences: Locale.preferredLanguages
        ) {
            append(localization)
        }

        append(normalizedAvailable["en"])
        availableLocalizations.forEach { append($0) }
        return result
    }

    private static func applicationIcon(for url: URL, bundle: Bundle?) -> UIImage {
        // 1. Try icon files declared in Info.plist (CFBundleIcons / CFBundleIconFiles).
        if let bundle {
            let candidates = iconFileCandidates(from: bundle)
            for name in candidates {
                if let image = loadIcon(named: name, in: bundle) {
                    return image
                }
            }
        }

        // 2. Fall back to common iOS icon filenames present inside the bundle.
        let commonNames = [
            "AppIcon60x60@3x", "AppIcon60x60@2x", "AppIcon60x60",
            "AppIcon40x40@3x", "AppIcon40x40@2x", "AppIcon40x40",
            "Icon-60@3x", "Icon-60@2x", "Icon-60",
            "Icon-76@2x", "Icon-76", "Icon-72@2x", "Icon-72",
            "Icon@2x", "Icon", "icon-120", "icon-180", "icon-152", "icon-167"
        ]
        for name in commonNames {
            if let image = loadIcon(named: name, in: bundle) {
                return image
            }
        }

        // 3. Scan the bundle root for any icon-ish PNG as a last resort.
        if let contents = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            let iconish = contents.filter {
                $0.pathExtension.lowercased() == "png"
                && $0.lastPathComponent.lowercased().contains("icon")
            }
            if let first = iconish.first, let data = try? Data(contentsOf: first),
               let image = UIImage(data: data) {
                return image
            }
        }

        // 4. Deterministic placeholder so the grid never shows a blank tile.
        return placeholderIcon(for: url)
    }

    private static func iconFileCandidates(from bundle: Bundle) -> [String] {
        var names: [String] = []
        let info = bundle.infoDictionary ?? [:]

        if let icons = info["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            names.append(contentsOf: files)
        }

        if let icons2x = info["CFBundleIcons~ipad"] as? [String: Any],
           let primary = icons2x["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            names.append(contentsOf: files)
        }

        if let files = info["CFBundleIconFiles"] as? [String] {
            names.append(contentsOf: files)
        }

        if let name = info["CFBundleIconName"] as? String {
            names.append(name)
        }

        return names
    }

    private static func loadIcon(named name: String, in bundle: Bundle?) -> UIImage? {
        guard let bundle else { return nil }
        let extensions = ["@3x.png", "@2x.png", ".png", "@3x~ipad.png", "@2x~ipad.png", "~ipad.png"]
        for ext in extensions {
            if let url = bundle.url(forResource: name, withExtension: nil),
               url.pathExtension.lowercased() == "png",
               let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                return image
            }
            if let url = bundle.url(forResource: name + ext, withExtension: nil),
               let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                return image
            }
        }
        if let url = bundle.url(forResource: name, withExtension: "png"),
           let data = try? Data(contentsOf: url),
           let image = UIImage(data: data) {
            return image
        }
        return nil
    }

    private static func placeholderIcon(for url: URL) -> UIImage {
        let size = CGSize(width: 120, height: 120)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            let rect = CGRect(origin: .zero, size: size)
            UIColor.systemBlue.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: size.width * 0.2237).fill()

            let name = (url.deletingPathExtension().lastPathComponent as NSString)
            let initial = name.substring(to: 1).uppercased()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 60, weight: .semibold),
                .foregroundColor: UIColor.white
            ]
            let str = NSAttributedString(string: initial, attributes: attrs)
            let textSize = str.size()
            str.draw(
                at: CGPoint(
                    x: (size.width - textSize.width) / 2,
                    y: (size.height - textSize.height) / 2
                )
            )
        }
    }
}
