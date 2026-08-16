import SwiftUI
import UIKit

struct LauncherSettingsView: View {
    @ObservedObject var settings: LauncherSettings
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("启动台设置")
                    .font(.system(size: 18, weight: .semibold))

                Spacer()

                Button {
                    isPresented = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 10) {
                Label("应用文件夹", systemImage: "folder")
                    .font(.system(size: 14, weight: .semibold))

                VStack(spacing: 0) {
                    if settings.applicationFolderPaths.isEmpty {
                        Text("尚未添加扫描目录")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 52)
                    } else {
                        ForEach(settings.applicationFolderPaths, id: \.self) { path in
                            folderRow(path)

                            if path != settings.applicationFolderPaths.last {
                                Divider()
                                    .padding(.leading, 36)
                            }
                        }
                    }
                }
                .background(Color(UIColor.systemFill).opacity(0.45), in: RoundedRectangle(cornerRadius: 10))

                HStack(spacing: 12) {
                    Button {
                        chooseApplicationFolders()
                    } label: {
                        Label("添加文件夹…", systemImage: "plus")
                    }

                    Button {
                        settings.restoreDefaultFolders()
                    } label: {
                        Label("恢复默认", systemImage: "arrow.counterclockwise")
                    }

                    Spacer()
                }
                .controlSize(.small)
            }

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                Label("背景壁纸", systemImage: "photo")
                    .font(.system(size: 14, weight: .semibold))

                WallpaperPickerRow(settings: settings)

                Toggle("使用系统桌面壁纸", isOn: $settings.useSystemWallpaper)
                    .font(.system(size: 13))

                Text("从相册选择一张图片作为启动台背景，或读取设备系统壁纸。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                Label("应用图标", systemImage: "app.dashed")
                    .font(.system(size: 14, weight: .semibold))

                HStack(spacing: 12) {
                    ForEach(LauncherIconChoice.allCases) { choice in
                        iconChoiceButton(choice)
                    }
                }

                Text("选择后会立即更新程序坞图标，并在下次启动时保留。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                Label("图标布局", systemImage: "square.grid.3x3")
                    .font(.system(size: 14, weight: .semibold))

                HStack(spacing: 18) {
                    layoutStepper(
                        title: "行数",
                        value: $settings.rowCount,
                        range: 3...6
                    )

                    layoutStepper(
                        title: "列数",
                        value: $settings.columnCount,
                        range: 4...8
                    )
                }

                Text("当前每页显示 \(settings.rowCount * settings.columnCount) 个应用，修改后立即重新分页。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 430)
    }

    private func iconChoiceButton(_ choice: LauncherIconChoice) -> some View {
        Button {
            settings.appIconChoice = choice
        } label: {
            VStack(spacing: 7) {
                Group {
                    if let image = choice.image {
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                    } else {
                        Image(systemName: "app")
                            .resizable()
                            .scaledToFit()
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 52, height: 52)

                Text(choice.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(
                settings.appIconChoice == choice
                    ? Color.accentColor.opacity(0.14)
                    : Color.primary.opacity(0.035),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(
                        settings.appIconChoice == choice
                            ? Color.accentColor.opacity(0.75)
                            : Color.primary.opacity(0.08),
                        lineWidth: settings.appIconChoice == choice ? 1.5 : 1
                    )
            }
        }
        .buttonStyle(.plain)
    }

    private func folderRow(_ path: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill")
                .foregroundStyle(.blue)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)

                Text(path)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Button {
                settings.removeApplicationFolder(path)
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
    }

    private func layoutStepper(
        title: String,
        value: Binding<Int>,
        range: ClosedRange<Int>
    ) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13, weight: .medium))

            Spacer()

            Stepper(value: value, in: range) {
                Text("\(value.wrappedValue)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .frame(width: 24)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(Color(UIColor.systemFill).opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }

    private func chooseApplicationFolders() {
        isPresented = false
        DispatchQueue.main.async {
            LauncherWindowController.shared.presentFolderPicker { urls in
                settings.addApplicationFolders(urls)
            }
        }
    }
}

// MARK: - Wallpaper picker

private struct WallpaperPickerRow: View {
    @ObservedObject var settings: LauncherSettings
    @State private var isShowingImagePicker = false

    var body: some View {
        HStack(spacing: 12) {
            if let image = settings.wallpaperImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 56, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(UIColor.systemFill).opacity(0.5))
                    .frame(width: 56, height: 40)
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    }
            }

            Button {
                isShowingImagePicker = true
            } label: {
                Label("选择图片…", systemImage: "photo.on.rectangle")
            }
            .controlSize(.small)

            if settings.wallpaperImageData != nil {
                Button(role: .destructive) {
                    settings.wallpaperImageData = nil
                } label: {
                    Label("移除", systemImage: "trash")
                }
                .controlSize(.small)
            }

            Spacer()
        }
        .sheet(isPresented: $isShowingImagePicker) {
            ImagePicker(imageData: Binding(
                get: { settings.wallpaperImageData },
                set: { settings.wallpaperImageData = $0 }
            ))
        }
    }
}

private struct ImagePicker: UIViewControllerRepresentable {
    @Binding var imageData: Data?
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: ImagePicker
        init(_ parent: ImagePicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                parent.imageData = image.pngData()
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
