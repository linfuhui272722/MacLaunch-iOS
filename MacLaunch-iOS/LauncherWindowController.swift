import UIKit
import SwiftUI

@MainActor
final class LauncherWindowController {
    static let shared = LauncherWindowController()

    private var window: UIWindow?
    private var hostingController: UIHostingController<ContentView>?

    var isVisible: Bool {
        window?.isHidden == false && window?.windowLevel != .init(rawValue: -1)
    }

    func show() {
        CrashLogger.trace("LauncherWindowController.show")
        guard let scene = activeScene() else {
            CrashLogger.trace("LauncherWindowController.show: no active scene")
            return
        }

        if window == nil {
            makeWindow(on: scene)
        }

        guard let window else {
            CrashLogger.trace("LauncherWindowController.show: no window")
            return
        }
        window.isHidden = false
        window.windowLevel = .statusBar
        window.makeKeyAndVisible()
        CrashLogger.trace("LauncherWindowController.show: window visible")

        // Rebuild the content on each show so the app list rescans.
        let host = UIHostingController(rootView: ContentView())
        hostingController = host
        window.rootViewController = host
        CrashLogger.trace("LauncherWindowController.show: hosted ContentView")
    }

    func hide() {
        window?.isHidden = true
        window?.windowLevel = .init(rawValue: -1)
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func presentFolderPicker(completion: @escaping ([URL]) -> Void) {
        guard let scene = activeScene(),
              let root = scene.keyWindow?.rootViewController else {
            completion([])
            return
        }

        let picker = FolderPickerViewController { urls in
            completion(urls)
        }
        picker.modalPresentationStyle = .formSheet
        root.present(UINavigationController(rootViewController: picker), animated: true)
    }

    private func makeWindow(on scene: UIWindowScene) {
        let window = UIWindow(windowScene: scene)
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = true
        window.windowLevel = .init(rawValue: -1)
        window.isHidden = true
        self.window = window
    }

    private func activeScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first
    }
}

extension UIWindowScene {
    var keyWindow: UIWindow? {
        windows.first(where: { $0.isKeyWindow }) ?? windows.first
    }
}

// MARK: - Folder picker (DocumentPicker-based directory selection)

private final class FolderPickerViewController: UIViewController {
    private let completion: ([URL]) -> Void
    private var documentPicker: UIDocumentPickerViewController?

    init(completion: @escaping ([URL]) -> Void) {
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "选择要扫描的应用文件夹"

        view.backgroundColor = .systemGroupedBackground

        let label = UILabel()
        label.text = "提示：选择 .app 文件所在的文件夹。\n若系统限制目录访问，可直接手动输入路径。"
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: 14)
        label.textColor = .secondaryLabel
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)

        let browseButton = UIButton(type: .system)
        browseButton.setTitle("浏览文件夹…", for: .normal)
        browseButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        browseButton.translatesAutoresizingMaskIntoConstraints = false
        browseButton.addTarget(self, action: #selector(browse), for: .touchUpInside)
        view.addSubview(browseButton)

        let pathField = UITextField()
        pathField.placeholder = "输入绝对路径，例如 /var/jb/Applications"
        pathField.borderStyle = .roundedRect
        pathField.font = .systemFont(ofSize: 14)
        pathField.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pathField)
        self.pathField = pathField

        let addButton = UIButton(type: .system)
        addButton.setTitle("添加路径", for: .normal)
        addButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        addButton.translatesAutoresizingMaskIntoConstraints = false
        addButton.addTarget(self, action: #selector(addManualPath), for: .touchUpInside)
        view.addSubview(addButton)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            browseButton.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 24),
            browseButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),

            pathField.topAnchor.constraint(equalTo: browseButton.bottomAnchor, constant: 16),
            pathField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            pathField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

            addButton.topAnchor.constraint(equalTo: pathField.bottomAnchor, constant: 16),
            addButton.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        ])

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .cancel,
            target: self,
            action: #selector(cancel)
        )
    }

    private weak var pathField: UITextField?

    @objc private func browse() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = true
        picker.delegate = self
        documentPicker = picker
        present(picker, animated: true)
    }

    @objc private func addManualPath() {
        let trimmed = (pathField?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        completion([URL(fileURLWithPath: trimmed, isDirectory: true)])
        dismiss(animated: true)
    }

    @objc private func cancel() {
        dismiss(animated: true)
    }
}

extension FolderPickerViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        completion(urls)
        dismiss(animated: true)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        dismiss(animated: true)
    }
}
