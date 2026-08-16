import SwiftUI
import UIKit

@main
struct MacLaunchApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            LaunchRootView()
                .preferredColorScheme(.dark)
                .ignoresSafeArea()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    override init() {
        // Earliest reliable Swift entry point: install crash/trace logging
        // before any view or controller is constructed.
        CrashLogger.setup()
        CrashLogger.trace("AppDelegate.init")
        super.init()
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        CrashLogger.trace("AppDelegate.didFinishLaunching")
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        CrashLogger.trace("AppDelegate.didBecomeActive")
        LauncherWindowController.shared.show()
    }
}

struct LaunchRootView: View {
    @State private var visible = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if visible {
                ContentView()
                    .transition(.opacity)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 52, weight: .light))
                        .foregroundStyle(.white.opacity(0.7))
                    Text("MacLaunch")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Button("打开启动台") {
                        LauncherWindowController.shared.show()
                        visible = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .onAppear {
            CrashLogger.trace("LaunchRootView.onAppear")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                visible = true
                LauncherWindowController.shared.show()
            }
        }
    }
}
