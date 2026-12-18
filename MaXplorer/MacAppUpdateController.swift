import AppKit
import SwiftUI
import OSLog
import Combine
import UniformTypeIdentifiers

/// Only check when requested from the application menu.
@MainActor
final class MacAppUpdateController: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var isBusy = false
    @Published private var fraction: Double?
    @Published private var progressTitle = ""
    private var window: NSWindow?
    private var operation: Task<Void, Never>?
    private let logger = Logger(subsystem: "doccolabs.MaXplorer", category: "Updates")

    func checkForUpdates() {
        guard !isBusy else {
            window?.makeKeyAndOrderFront(nil)
            return
        }
        isBusy = true
        operation = Task { [self] in
            defer {
                closeProgress()
                isBusy = false
                operation = nil
            }
            let downloaded: URL
            let manifest: MacUpdateManifest
            showProgress("Checking for updates…")
            do {
                manifest = try await MacUpdateClient().fetchManifest()
                try Task.checkCancellation()
                let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                guard try MacUpdateVersion(manifest.version) > MacUpdateVersion(current) else {
                    closeProgress()
                    _ = prompt("You’re up to date", "MaXplorer \(current) is up to date.", buttons: ["OK"])
                    return
                }
                closeProgress()
            } catch {
                closeProgress()
                if !Task.isCancelled {
                    log("Update check failed", error: error)
                    _ = prompt("Unable to check for updates", "Please try again later.", buttons: ["OK"])
                }
                return
            }
            guard !Task.isCancelled else { return }
            guard offerUpdate(version: manifest.version, releaseDate: manifest.releaseDate,
                              notes: manifest.changelog) else { return }
            let savePanel = NSSavePanel()
            savePanel.title = "Save MaXplorer Update"
            savePanel.message = "Choose where to save the update disk image before installing it."
            savePanel.nameFieldStringValue = "maxplorer-\(manifest.version).dmg"
            savePanel.allowedContentTypes = [.diskImage]
            guard savePanel.runModal() == .OK, let destination = savePanel.url else { return }
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            showProgress("Downloading MaXplorer \(manifest.version)…")
            do {
                downloaded = try await MacUpdateClient().download(manifest, to: destination) { [weak self] value in
                    self?.fraction = value
                }
                try Task.checkCancellation()
            } catch {
                closeProgress()
                if !Task.isCancelled {
                    log("Update download failed", error: error)
                    _ = prompt("Download failed", downloadErrorMessage(error), buttons: ["OK"])
                }
                return
            }
            closeProgress()
            guard prompt("Update ready to install",
                         "Would you like to update now?\n\nMaXplorer will open the downloaded disk image. Quit MaXplorer, then drag the new app into Applications and choose Replace. Your settings are kept.",
                         buttons: ["Open Disk Image", "Later"]) == .alertFirstButtonReturn else { return }
            if NSWorkspace.shared.open(downloaded) {
                if prompt("Finish updating in Finder",
                          "Quit MaXplorer, then drag MaXplorer from the disk image into Applications and choose Replace. Reopen the app when copying finishes.",
                          buttons: ["Quit MaXplorer", "Keep Open"]) == .alertFirstButtonReturn {
                    NSApp.terminate(nil)
                }
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([downloaded])
                _ = prompt("Unable to open the update", "Open the saved disk image in Finder.", buttons: ["OK"])
            }
        }
    }

    #if DEBUG
    func previewUpdate() {
        _ = offerUpdate(version: "1.10", releaseDate: "Preview",
                        notes: "Check for updates from the MaXplorer menu.\nInstall MaXplorer with Homebrew.",
                        preview: true)
    }
    #endif

    private func offerUpdate(version: String, releaseDate: String, notes: String, preview: Bool = false) -> Bool {
        let subtitle = preview ? "Preview only. No download will start." : "Released \(releaseDate)"
        return prompt("MaXplorer \(version) is available",
                      "\(subtitle)\n\nWould you like to download the update?",
                      buttons: ["Download", "Maybe Later"], details: notes) == .alertFirstButtonReturn
    }

    private func downloadErrorMessage(_ error: Error) -> String {
        if case MacUpdateError.checksumMismatch = error {
            return error.localizedDescription
        }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "The internet connection was lost. Check your connection and try again."
            case .timedOut: return "The download timed out. Please try again later."
            default: break
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError {
            return "There isn’t enough free disk space. Free some space and try again."
        }
        return "The update could not be downloaded or saved. Please try again later."
    }

    private func log(_ context: String, error: Error) {
        let detail = "[Updates] \(context): \(String(reflecting: error))"
        logger.error("\(detail, privacy: .private)")
    }

    private func prompt(_ title: String, _ message: String, buttons: [String], details: String? = nil) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = title
        // Bound text from the website so malformed metadata cannot create an unusable alert.
        alert.informativeText = String(message.prefix(3_000))
        if let details {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 160))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let text = NSTextView(frame: scroll.bounds)
            text.string = details
            text.font = .systemFont(ofSize: NSFont.systemFontSize)
            text.isEditable = false
            text.isHorizontallyResizable = false
            text.isVerticallyResizable = true
            text.autoresizingMask = [.width]
            text.textContainer?.widthTracksTextView = true
            text.textContainerInset = NSSize(width: 8, height: 8)
            scroll.documentView = text
            alert.accessoryView = scroll
        }
        buttons.forEach { alert.addButton(withTitle: $0) }
        return alert.runModal()
    }

    private func showProgress(_ title: String) {
        closeProgress()
        fraction = nil
        progressTitle = title
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 150),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "MaXplorer Update"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: MacUpdateProgressView().environmentObject(self))
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func closeProgress() {
        window?.delegate = nil
        window?.close()
        window = nil
    }

    fileprivate func cancel() {
        operation?.cancel()
        closeProgress()
    }

    func windowWillClose(_ notification: Notification) { cancel() }

    private nonisolated struct MacUpdateProgressView: View {
        @EnvironmentObject var controller: MacAppUpdateController

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text(controller.progressTitle).font(.headline)
                if let fraction = controller.fraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Update download progress")
                    Text("\(Int(fraction * 100))% downloaded").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(controller.progressTitle)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { controller.cancel() }.keyboardShortcut(.cancelAction)
                }
            }
            .padding(24)
            .frame(width: 420)
        }
    }
}
