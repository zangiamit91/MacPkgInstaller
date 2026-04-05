import SwiftUI
import UniformTypeIdentifiers
import AppKit

enum PackageStatus: Equatable {
    case pending
    case installing
    case done
    case openedVolume(String)
    case openedApp(appPath: String, mountPath: String)
    case failed(String)
}

struct PackageItem: Identifiable {
    let id: UUID
    let url: URL
    var status: PackageStatus
    var displayName: String { url.lastPathComponent }
}

struct DeletePrompt: Identifiable {
    let id = UUID()
    let items: [URL]
}

@MainActor
final class PackageInstallerViewModel: ObservableObject {
    @Published var packages: [PackageItem] = []
    @Published var selectedIds: Set<UUID> = []
    @Published var isDropTargeted = false
    @Published var statusMessage = "Add .pkg, .mpkg, or .dmg files to install."
    @Published var isInstalling = false
    @Published var deletePrompt: DeletePrompt?
    @Published var askToDeleteInstallers: Bool {
        didSet {
            UserDefaults.standard.set(askToDeleteInstallers, forKey: Self.askToDeleteKey)
            if !askToDeleteInstallers {
                deletePrompt = nil
                pendingDeleteUrls.removeAll()
            }
        }
    }
    @Published var autoOpenInstallerApps: Bool {
        didSet {
            UserDefaults.standard.set(autoOpenInstallerApps, forKey: Self.autoOpenAppsKey)
        }
    }
    @Published var autoEjectDMGs: Bool {
        didSet {
            UserDefaults.standard.set(autoEjectDMGs, forKey: Self.autoEjectKey)
        }
    }
    
    private let installer = PackageInstaller()
    private var panel: NSOpenPanel?
    
    private static let allowedExtensions = ["pkg", "mpkg", "dmg"]
    private static let askToDeleteKey = "askToDeleteInstallers"
    private static let autoOpenAppsKey = "autoOpenInstallerApps"
    private static let autoEjectKey = "autoEjectDMGs"
    
    private struct AppExitCleanup {
        let mountPath: String?
        let sourceURLs: [URL]
    }
    
    private var pendingDeleteUrls: Set<URL> = []
    private var activeInstallerAppPIDs: Set<pid_t> = []
    private var appExitCleanup: [pid_t: AppExitCleanup] = [:]
    private var terminationObserver: NSObjectProtocol?
    
    init() {
        let storedValue = UserDefaults.standard.object(forKey: Self.askToDeleteKey) as? Bool
        askToDeleteInstallers = storedValue ?? true
        let storedOpenApps = UserDefaults.standard.object(forKey: Self.autoOpenAppsKey) as? Bool
        autoOpenInstallerApps = storedOpenApps ?? true
        let storedEject = UserDefaults.standard.object(forKey: Self.autoEjectKey) as? Bool
        autoEjectDMGs = storedEject ?? true
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.handleInstallerAppTerminated(app)
        }
    }

    deinit {
        if let observer = terminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
    
    func handleDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                    guard let self = self, let url = url else { return }
                    Task { @MainActor in
                        if Self.allowedExtensions.contains(url.pathExtension.lowercased()) {
                            self.addPackage(url: url)
                        }
                    }
                }
            }
        }
        return accepted
    }
    
    func addPackage(url: URL) {
        if !packages.contains(where: { $0.url.path == url.path }) {
            packages.append(PackageItem(id: UUID(), url: url, status: .pending))
            statusMessage = "\(packages.count) package(s) ready to install."
        }
    }
    
    func addPackages(urls: [URL]) {
        for url in urls {
            addPackage(url: url)
        }
    }
    
    func remove(_ item: PackageItem) {
        packages.removeAll { $0.id == item.id }
        updateStatusMessage()
    }
    
    func clearAll() {
        packages.removeAll()
        statusMessage = "Add .pkg, .mpkg, or .dmg files to install."
    }
    
    func openFilePanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = ["pkg", "mpkg", "dmg"].compactMap { UTType(filenameExtension: $0) }
        if panel.allowedContentTypes.isEmpty {
            panel.allowedContentTypes = [.data]
        }
        panel.message = "Select .pkg, .mpkg, or .dmg files to install"
        panel.begin { response in
            if response == .OK {
                self.addPackages(urls: panel.urls)
            }
        }
        self.panel = panel
    }
    
    func installAll() {
        let pendingIndices = packages.indices.filter { if case .pending = packages[$0].status { return true }; return false }
        guard !pendingIndices.isEmpty else {
            statusMessage = "No pending packages to install."
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.requestUserAttention(.criticalRequest)
        isInstalling = true
        for index in pendingIndices {
            packages[index].status = .installing
        }
        statusMessage = "Installing… (enter your password once)"
        Task {
            let items = pendingIndices.map { i in
                (path: packages[i].url.path, isDMG: packages[i].url.pathExtension.lowercased() == "dmg")
            }
            var successfulUrls: [URL] = []
            var openedImmediateUrls: [URL] = []
            do {
                let results = try await installer.installAll(items: items)
                for (idx, result) in results.enumerated() {
                    let packageIndex = pendingIndices[idx]
                    let sourceURL = packages[packageIndex].url
                    switch result {
                    case .success:
                        packages[packageIndex].status = .done
                        successfulUrls.append(sourceURL)
                    case .openedVolume(let mountPath):
                        packages[packageIndex].status = .openedVolume(mountPath)
                        openVolume(path: mountPath)
                        openedImmediateUrls.append(sourceURL)
                    case .openedApp(let appPath, let mountPath):
                        if autoOpenInstallerApps {
                            packages[packageIndex].status = .openedApp(appPath: appPath, mountPath: mountPath)
                            let launched = await openInstallerApp(appPath: appPath, mountPath: mountPath, sourceURL: sourceURL)
                            if !launched {
                                packages[packageIndex].status = .openedVolume(mountPath)
                                openVolume(path: mountPath)
                                openedImmediateUrls.append(sourceURL)
                            }
                        } else {
                            packages[packageIndex].status = .openedVolume(mountPath)
                            openVolume(path: mountPath)
                            openedImmediateUrls.append(sourceURL)
                        }
                    case .failure(let message):
                        packages[packageIndex].status = .failed(message)
                    }
                }
            } catch {
                for index in pendingIndices {
                    packages[index].status = .failed(error.localizedDescription)
                }
            }
            isInstalling = false
            updateStatusMessage()
            enqueueDeleteCandidates(urls: successfulUrls + openedImmediateUrls)
        }
    }
    
    private func updateStatusMessage() {
        let done = packages.filter { if case .done = $0.status { return true }; return false }.count
        let failed = packages.filter { if case .failed = $0.status { return true }; return false }.count
        let opened = packages.filter {
            switch $0.status {
            case .openedVolume, .openedApp:
                return true
            default:
                return false
            }
        }.count
        if packages.isEmpty {
            statusMessage = "Add .pkg, .mpkg, or .dmg files to install."
        } else if done == packages.count {
            statusMessage = "All \(done) package(s) installed successfully."
        } else {
            var parts: [String] = []
            if done > 0 { parts.append("\(done) installed") }
            if opened > 0 { parts.append("\(opened) opened for manual install") }
            if failed > 0 { parts.append("\(failed) failed") }
            if parts.isEmpty {
                statusMessage = "\(packages.count) package(s) ready to install."
            } else {
                statusMessage = parts.joined(separator: ", ") + "."
            }
        }
    }

    func openVolume(path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func openInstallerAppManually(path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    func ejectVolume(path: String) {
        detachVolume(path: path)
    }

    func confirmDeleteInstallers(urls: [URL]) {
        deletePrompt = nil
        guard !urls.isEmpty else { return }
        if autoEjectDMGs {
            ejectVolumesForDelete(urls: urls)
        }
        let failed = moveToTrash(urls: urls)
        updateStatusMessage()
        if !failed.isEmpty {
            statusMessage = "Installed, but couldn't move \(failed.count) file(s) to Trash."
        }
    }

    private func openInstallerApp(appPath: String, mountPath: String, sourceURL: URL) async -> Bool {
        let appURL = URL(fileURLWithPath: appPath)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { [weak self] app, _ in
                guard let self = self else {
                    continuation.resume(returning: false)
                    return
                }
                if let app = app {
                    self.activeInstallerAppPIDs.insert(app.processIdentifier)
                    self.appExitCleanup[app.processIdentifier] = AppExitCleanup(mountPath: mountPath, sourceURLs: [sourceURL])
                    continuation.resume(returning: true)
                } else {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    private func handleInstallerAppTerminated(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard let cleanup = appExitCleanup.removeValue(forKey: pid) else { return }
        activeInstallerAppPIDs.remove(pid)
        if autoEjectDMGs, let mountPath = cleanup.mountPath {
            detachVolume(path: mountPath)
        }
        enqueueDeleteCandidates(urls: cleanup.sourceURLs)
    }

    private func enqueueDeleteCandidates(urls: [URL]) {
        guard askToDeleteInstallers else { return }
        for url in urls {
            pendingDeleteUrls.insert(url)
        }
        presentDeletePromptIfPossible()
    }

    private func presentDeletePromptIfPossible() {
        guard askToDeleteInstallers else {
            pendingDeleteUrls.removeAll()
            return
        }
        guard deletePrompt == nil else { return }
        guard !isInstalling else { return }
        guard activeInstallerAppPIDs.isEmpty else { return }
        let existing = pendingDeleteUrls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            pendingDeleteUrls.removeAll()
            return
        }
        deletePrompt = DeletePrompt(items: Array(existing))
        pendingDeleteUrls.removeAll()
    }

    private func ejectVolumesForDelete(urls: [URL]) {
        let urlPaths = Set(urls.map { $0.path })
        let mountPaths = packages.compactMap { item -> String? in
            guard urlPaths.contains(item.url.path) else { return nil }
            switch item.status {
            case .openedVolume(let mountPath):
                return mountPath
            case .openedApp(_, let mountPath):
                return mountPath
            default:
                return nil
            }
        }
        for mountPath in Set(mountPaths) {
            detachVolume(path: mountPath)
        }
    }

    private func detachVolume(path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["detach", path, "-force"]
        try? process.run()
    }

    private func moveToTrash(urls: [URL]) -> [URL] {
        var failed: [URL] = []
        for url in urls {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } catch {
                failed.append(url)
            }
        }
        return failed
    }
}
