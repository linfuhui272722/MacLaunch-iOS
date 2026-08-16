# MacLaunch-iOS

## 项目概览

iPadOS 全屏应用启动台（Launchpad 替代）。SwiftUI 做布局/设置，UIKit 做窗口与图标渲染，Core Animation 做翻页与拖拽动画。面向 **TrollStore / 越狱**设备，部署目标 iOS 15+。

## 文件结构

- `MacLaunch-iOS/MacLaunchApp.swift` — @main App（UIApplicationDelegateAdaptor + WindowGroup）
- `MacLaunch-iOS/LauncherWindowController.swift` — UIWindow 全屏 + 文件夹选择器
- `MacLaunch-iOS/AppEntry.swift` — InstalledApp + AppLibrary（扫描 .app bundle，解析 Info.plist 图标）
- `MacLaunch-iOS/AppLauncher.swift` — LSApplicationWorkspace 私有封装启动其他 app
- `MacLaunch-iOS/LaunchpadLayout.swift` / `LauncherSettings.swift` — 数据层（UIImage）+ UserDefaults 持久化
- `MacLaunch-iOS/CoreAnimationPager.swift` — 桥接 + 布局算法
- `MacLaunch-iOS/LaunchpadPagingView.swift` — UIView 翻页器（弹簧物理 + 拖拽状态机）
- `MacLaunch-iOS/LaunchpadItemTileView.swift` — 图标瓦片 + 页面视图
- `MacLaunch-iOS/FolderOverlay.swift` — 文件夹浮层
- `MacLaunch-iOS/ContentView.swift` — 主界面
- `MacLaunch-iOS/Info.plist` / `MacLaunch-iOS/MacLaunch.entitlements` — 权限与配置
- `build_ipa.sh` + `gen_png.py` — Linux 交叉编译脚本

## 核心技术点

- 翻页：CADisplayLink 自实现弹簧积分（stiffness/damping 区分交互中/吸附中、精确/离散输入）
- 拖拽：代理 UIImageView 跟随，原 tile alpha=0，三态 drop（merge/reorder/边缘翻页）
- 应用扫描：避免预取 isPackageKey（会跳过 Safari 符号链接），不用 skipsHiddenFiles
- 名字本地化：loctable/strings 双解析 + 简繁中文回退链
- 拖拽用 UILongPressGestureRecognizer（与翻页 UIPanGestureRecognizer 解耦）
- 私有 API（LSApplicationWorkspace）经 objc_getClass 动态查找，无需私有头文件

## 构建

### Linux 交叉编译（开源工具链，无需 Xcode）

`build_ipa.sh` 在 Debian 13 x86_64 上交叉编译出可装的 IPA，**完全不依赖 Apple 闭环工具链**。所需工具链（路径可用环境变量 `TOOLCHAINS_DIR` / `SDK_DIR` 覆盖）：

- kabiroberai/swift-toolchain-linux v2.3.0（Swift 5.8）交叉前端
- L1ghtmann/iOSToolchain（clang-13 + ld64 + ldid）
- theos/sdks `iPhoneOS16.5.sdk`
- iOS Swift 运行时与 prebuilt-modules（16.4）

关键点：
- 编译必须传 `-resource-dir` 指向 iOS Swift 模块，否则会用宿主工具链的 Dispatch 模块导致重定义冲突。
- 链接直接调 ld64（swiftc 驱动会误用宿主 /usr/bin/ld）。需 `-syslibroot $SDK` 让框架从 SDK 解析，`-platform_version ios 15.0 16.5` 定版本。
- 静态链入 `libswiftCompatibility5x.a` + `libclang_rt.ios.a`（提供 `___isPlatformVersionAtLeast`）。Swift 运行时本体走动态库（设备自带 `/usr/lib/swift`，靠 `-rpath /usr/lib/swift`）。
- 无 actool：用 `gen_png.py`（纯 Python zlib）生成纯色 AppIcon PNG，平铺进 .app 根目录。
- 签名用 `ldid -S<entitlements>` 注入 TrollStore 权限（platform-application / no-container / lsd.applisting 等），cryptid=0。

产物：`build/MacLaunch.ipa`（Payload/MacLaunch.app/：MacLaunch 可执行、Info.plist、AppIcon*.png）。

### Xcode（Mac）

在 Xcode 新建 iOS App 工程（iOS 15.0+），加入 `MacLaunch-iOS/` 下所有文件，`INFOPLIST_FILE` 指向 `Info.plist`，关闭 `GENERATE_INFOPLIST_FILE`，TrollStore 安装。

## 环境约束

- Linux 交叉编译已打通。Swift 源码改动可重新编译验证；运行时行为仍需在真机/TrollStore 验证。

## 已踩坑记录（重要，避免重蹈）

- **SDK 版本必须匹配设备系统**：用 iPhoneOS16.5.sdk 编译、跑在 iPadOS 15.5 上会 dyld "Symbol missing: `_$s10Foundation3URLVMa`"（Foundation.URL 类型元数据）。iOS 16 改了 Swift ABI：overlay 符号由系统框架 .tbd 声明并绑定到 Foundation.framework，但 iOS 15.5 的 Foundation.framework 不含这些符号（在 libswiftFoundation.dylib）→ dyld abort。修复：用 `iPhoneOS15.5.sdk`（与设备一致）编译，`-platform_version ios 15.0 15.5`。当前 SDK 在 `/workspace/toolchains/sdks-repo/iPhoneOS15.5.sdk`（来自 xybp888/iOS-SDKs）。
- **TrollStore entitlements：`platform-application` 必须无 `com.apple.developer.` 前缀**。带前缀的 `com.apple.developer.platform-application` 被 amfid 拒绝 → dyld 前 SIGKILL → 无 .ips 无日志。正确写法照抄 Filza TrollStore 版：`platform-application`（无前缀）+ `com.apple.security.exception.files.absolute-path.read-write = ["/"]` 读文件系统，不用 no-sandbox/no-container。详见 `MacLaunch-iOS.entitlements`。
- **iOS 15.5 没有 libswift_StringProcessing.dylib**，不要引用（正则等）。libswift_Concurrency.dylib 系统有，链接 `/usr/lib/swift/libswift_Concurrency.dylib` 即可，不要嵌入。
- **iOS app 不能用 `Process`/NSTask**：启动外部进程用 `posix_spawn`。`AppLauncher.openViaCommandLine` 即此实现。
- dyld 阶段崩溃无 maclaunch.log（Swift 没起来）；有 `.ips` 说明进程跑到了 dyld 符号绑定阶段（无 entitlements 时 amfid 放行）。诊断 entitlements 问题用 A/B：noent（无权限）vs 带权限版对比。
