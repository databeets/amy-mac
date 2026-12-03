import AmyCore
import AppKit
import SwiftUI

final class AmyAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if let icon = AmyResources.appIconImage() {
            NSApp.applicationIconImage = icon
        }
        Task { @MainActor in
            AmyAppModel.shared.startMonitoring()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Task { @MainActor in
            AmyAppModel.shared.stopMonitoring()
        }
    }
}

@main
struct AmyApp: App {
    @NSApplicationDelegateAdaptor(AmyAppDelegate.self) private var appDelegate
    @State private var model = AmyAppModel.shared

    var body: some Scene {
        Window("Amy — Chief of Staff", id: "main") {
            MainStudioView(model: model)
                .modifier(AmyURLHandlingModifier(model: model))
        }
        .defaultSize(width: 1000, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Q&A Session") {
                    _ = model.createNewScratchSession()
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(after: .toolbar) {
                Button("Refresh Kaban Overview") {
                    Task { await model.refreshKabanState() }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }

        Window("Capture to Kaban", id: "capture") {
            CaptureWindowView(model: model)
                .modifier(AmyURLHandlingModifier(model: model))
        }
        .defaultSize(width: 520, height: 420)
        .handlesExternalEvents(matching: ["amy://capture"])

        Window("Review Parked Items", id: "parked") {
            ParkedWalkthroughView(model: model)
                .modifier(AmyURLHandlingModifier(model: model))
        }
        .defaultSize(width: 640, height: 560)
        .handlesExternalEvents(matching: ["amy://parked"])

        Settings {
            SettingsView(model: model)
        }

        MenuBarExtra {
            MenuBarPopoverView(model: model)
        } label: {
            AmyMenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct AmyURLHandlingModifier: ViewModifier {
    let model: AmyAppModel

    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                model.handleIncomingURL(url) { windowID in
                    openWindow(id: windowID)
                }
            }
            .onAppear {
                NotificationService.shared.routeHandler = { url in
                    model.handleIncomingURL(url) { windowID in
                        openWindow(id: windowID)
                    }
                }
            }
    }
}

private struct AmyMenuBarLabel: View {
    let model: AmyAppModel

    private static let templateImage: NSImage? = AmyResources.menuBarTemplateImage()

    var body: some View {
        let attentionCount = model.needsInputCount + model.stuckCount
        HStack(spacing: 4) {
            if let image = Self.templateImage {
                Image(nsImage: image)
            } else {
                Image(systemName: "person.crop.circle")
            }
            if model.isConnected && attentionCount > 0 {
                Text("\(attentionCount)")
                    .font(.caption2.monospacedDigit())
            }
        }
        .accessibilityLabel("Amy Chief of Staff")
    }
}
