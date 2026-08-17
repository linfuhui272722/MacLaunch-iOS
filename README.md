# MacLaunch for iPadOS

把 MacLaunch(https://github.com/ofocfc/MacLaunch) 的全屏应用启动台体验完整移植到 iPadOS，面向 **TrollStore / 越狱** 设备。

## 与 macOS 版的关系

这是 MacLaunch 的 iPadOS 移植版，**保留全部功能与交互**，仅把平台层从 AppKit 换成 UIKit：

| macOS (AppKit) | iPadOS (UIKit) |
|---|---|
| `NSPanel` 全屏覆盖窗口 | `UIWindow` + `windowLevel = .statusBar` |
| `NSScreen.visibleFrame` Dock 避让 | `safeAreaInsets`（顶部状态栏 / 底部 home indicator） |
| `NSWorkspace.shared.icon(forFile:)` | 扫描 `.app` bundle，解析 Info.plist 图标键 + 直接读 PNG |
| `NSWorkspace.shared.openApplication` | `LSApplicationWorkspace.openApplication(withBundleIdentifier:)`（私有，越狱可用） |
| `NSEvent.addLocalMonitorForEvents` (Esc) | 点击空白处 / `UIApplication` 生命周期退出 |
| `NSVisualEffectView` | `UIVisualEffectView` / SwiftUI `.ultraThinMaterial` |
| 桌面壁纸 `NSWorkspace.desktopImageURL` | 读取 `/var/mobile/Library/SpringBoard/HomeBackground` 或自定义壁纸 |
| `NSOpenPanel` 选文件夹 | `UIDocumentPickerViewController` + 手动输入路径 |
| `CADisplayLink`（CAFrameRateRange） | `CADisplayLink`（`preferredFrameRateRange`） |
| `NSView` / `NSScrollView` / `NSImageView` | `UIView` 自管位移 + `UIImageView` |

核心的 **弹簧翻页 + 跟手 + 边界回弹 + 拖拽排序/合并/拖出/边缘翻页** 状态机原样移植，`LaunchpadPagingView` 与 macOS 版一一对应。

## 应用来源（关键差异）

macOS 版扫描 `/Applications`。iPadOS 版在 TrollStore / 越狱环境下，**以 root 权限扫描**：

- `/private/var/containers/Bundle/Application`
- `/var/jb/Applications`

可在设置中增删扫描目录。应用名与图标的本地化逻辑（loctable / strings 解析、简繁中文回退链）完全保留。

## 启动其他应用

通过私有类 `LSApplicationWorkspace`：

```swift
LSApplicationWorkspace.defaultWorkspace()
    .openApplication(withBundleIdentifier: bundleID)
```

失败时回退到读取 `CFBundleURLTypes` 的 URL scheme，用 `UIApplication.open` 打开。

## 文件结构

```
MacLaunch-iOS/MacLaunch-iOS/
├── MacLaunchApp.swift              # @main App 入口
├── LauncherWindowController.swift  # 全屏窗口 + 文件夹选择器
├── AppEntry.swift                  # InstalledApp + AppLibrary 扫描器
├── AppLauncher.swift               # LSApplicationWorkspace 封装
├── LaunchpadLayout.swift           # 排序/文件夹数据 + 持久化
├── LauncherSettings.swift          # 设置持久化
├── LauncherSettingsView.swift      # 设置界面 + 壁纸选择
├── ContentView.swift               # 主界面 + 壁纸 + 搜索 + 安全区
├── CoreAnimationPager.swift        # SwiftUI 桥接 + 布局算法
├── LaunchpadPagingView.swift       # 翻页 + 弹簧物理 + 拖拽状态机
├── LaunchpadItemTileView.swift     # 图标瓦片 + 页面视图
├── FolderOverlay.swift             # 文件夹浮层
├── Info.plist                      # 含 TrollStore 平台应用键
└── Assets.xcassets                 # 图标资源
```

## 构建

### 方式一：Linux 交叉编译（开源工具链，无需 Xcode）

仓库自带 `build_ipa.sh`，可在 Debian 13 x86_64 上用开源工具链交叉编译出可装的 IPA，**完全不依赖 Apple 闭环工具链**。所需工具链：

- [kabiroberai/swift-toolchain-linux](https://github.com/kabiroberai/SwiftCrossToolchains) v2.3.0（Swift 5.8 交叉前端）
- [L1ghtmann/iOSToolchain](https://github.com/L1ghtmann/iOSToolchain)（clang-13 + ld64 + ldid）
- [theos/sdks](https://github.com/theos/sdks) `iPhoneOS15.5.sdk`

```bash
# 默认工具链路径见脚本顶部，可用环境变量覆盖：
TOOLCHAINS_DIR=/path/to/linux SDK_DIR=/path/to/iPhoneOS16.5.sdk ./build_ipa.sh
# 产物：build/MacLaunch.ipa
```

技术要点（详见 `AGENTS.md`）：编译器必须传 `-resource-dir` 指向 iOS Swift 模块；链接直接调 ld64 并用 `-syslibroot`/`-platform_version`；静态链入 `libswiftCompatibility5x.a` 与 `libclang_rt.ios.a`（提供 `___isPlatformVersionAtLeast`），Swift 运行时本体走设备自带动态库（`-rpath /usr/lib/swift`）；无 actool，用 `gen_png.py`（纯 Python zlib）生成 AppIcon；签名用 `ldid -S<entitlements>` 注入 TrollStore 权限。

### 方式二：Xcode（Mac）

1. 在 Xcode 新建 iOS App 工程（iOS 15.0+），删除自动生成的 `ContentView.swift` / `App` 文件。
2. 将 `MacLaunch-iOS/` 下所有 `.swift` 文件、`Assets.xcassets`、`Info.plist` 拖入工程。
3. Build Settings 中 `INFOPLIST_FILE` 指向 `Info.plist`；关闭 `GENERATE_INFOPLIST_FILE`。
4. Deployment Target 设为 iOS 15.0，设备选 iPad 或 iPhone。
5. 用 TrollStore 安装 `.ipa`，或越狱环境直接签名安装。

## 权限说明

`MacLaunch-iOS/MacLaunch.entitlements` 包含 TrollStore 所需的平台应用键：

- `com.apple.developer.platform-application`
- `com.apple.private.security.no-container`
- `com.apple.lsd.applisting`（读取应用列表）

这些键让应用以平台应用身份运行，可读取 `/private/var/containers/Bundle/Application`、`/var/jb/Applications` 及系统壁纸，无需逐文件授权。普通 App Store 签名无法使用这些键。

## 交互

- 横向滑动翻页，跟手 + 弹簧吸附 + 边界回弹
- 长按图标进入拖拽：拖到另一图标上合并成文件夹，拖到间隙重排序，拖到屏幕边缘自动翻页
- 点击应用启动并隐藏启动台
- 点击空白处退出
- 搜索框按名称实时过滤（含文件夹内应用）
- 文件夹内可重命名、拖拽排序、拖出解散
- 设置：扫描目录、行列数、应用图标、自定义/系统壁纸
