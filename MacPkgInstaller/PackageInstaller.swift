import Foundation

/// Installs .pkg/.mpkg files and mounts .dmg files (installing any .pkg inside).
/// Use installAll() to run everything with one password prompt.
final class PackageInstaller {

    private struct MountedImage {
        let mountPath: String
        let device: String?
    }

    private enum DMGPlan {
        case packages(pkgPaths: [String], mountPath: String)
        case installerApp(appPath: String, mountPath: String)
        case openVolume(mountPath: String)
    }

    /// Result per item: success or failure message.
    enum ItemResult {
        case success
        case openedVolume(String)
        case openedApp(appPath: String, mountPath: String)
        case failure(String)
    }

    /// Escapes a path for use inside double quotes in a shell script.
    private func escapeForShell(_ path: String) -> String {
        return path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
    }

    private func escapeForAppleScript(_ value: String) -> String {
        return value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func runProcess(_ executable: String, arguments: [String]) throws -> (status: Int32, stdout: Data, stderr: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, outData, errData)
    }

    private func attachDMG(at path: String) throws -> MountedImage {
        let result = try runProcess("/usr/bin/hdiutil", arguments: [
            "attach",
            path,
            "-nobrowse",
            "-noverify",
            "-noautoopen",
            "-plist"
        ])
        if result.status != 0 {
            let err = String(data: result.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = err?.isEmpty == false ? err! : "mount failed (\(result.status))"
            throw InstallError.scriptError(message)
        }
        let plist = try PropertyListSerialization.propertyList(from: result.stdout, options: [], format: nil)
        guard let dict = plist as? [String: Any],
              let entities = dict["system-entities"] as? [[String: Any]] else {
            throw InstallError.scriptError("mount failed (invalid response)")
        }
        let mountPath = entities.compactMap { $0["mount-point"] as? String }.first
        let device = entities.compactMap { $0["dev-entry"] as? String }.first
        guard let mountPath else {
            throw InstallError.scriptError("mount failed (no mount point)")
        }
        return MountedImage(mountPath: mountPath, device: device)
    }

    private func detachVolume(path: String) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["detach", path, "-force"]
        try? process.run()
    }

    private func scanMountedDMG(at mountPath: String) -> DMGPlan {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: mountPath)
        var packageURLs: [URL] = []
        var appURLs: [URL] = []

        let topLevel = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for item in topLevel {
            let ext = item.pathExtension.lowercased()
            if ext == "pkg" || ext == "mpkg" {
                packageURLs.append(item)
                continue
            }
            if ext == "app" {
                appURLs.append(item)
                continue
            }
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                let subItems = (try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                for sub in subItems {
                    let subExt = sub.pathExtension.lowercased()
                    if subExt == "pkg" || subExt == "mpkg" {
                        packageURLs.append(sub)
                    } else if subExt == "app" {
                        appURLs.append(sub)
                    }
                }
            }
        }

        let filteredPackages = packageURLs.filter { url in
            let lower = url.lastPathComponent.lowercased()
            return !(lower.contains("uninstall") || lower.contains("remove"))
        }
        if !filteredPackages.isEmpty {
            return .packages(pkgPaths: filteredPackages.map { $0.path }, mountPath: mountPath)
        }

        if !appURLs.isEmpty {
            var chosen: URL?
            var installerApp: URL?
            for app in appURLs {
                let lower = app.lastPathComponent.lowercased()
                if lower.contains("install") || lower.contains("installer") || lower.contains("setup") {
                    installerApp = app
                    break
                }
                if chosen == nil {
                    chosen = app
                }
            }
            if let installerApp {
                return .installerApp(appPath: installerApp.path, mountPath: mountPath)
            }
            if appURLs.count == 1, let chosen {
                return .installerApp(appPath: chosen.path, mountPath: mountPath)
            }
        }

        return .openVolume(mountPath: mountPath)
    }

    private func runPrivilegedScript(_ script: String, prompt: String) throws -> String {
        let escapedForAppleScript = escapeForAppleScript(script)
        let escapedPrompt = escapeForAppleScript(prompt)
        let appleScriptSource = "do shell script \"\(escapedForAppleScript)\" with administrator privileges with prompt \"\(escapedPrompt)\""
        guard let appleScript = NSAppleScript(source: appleScriptSource) else {
            throw InstallError.scriptError("Could not create script.")
        }
        var error: NSDictionary?
        let result = appleScript.executeAndReturnError(&error)
        if let err = error {
            let msg = (err[NSAppleScript.errorMessage] as? String) ?? "Installation failed."
            throw InstallError.scriptError(msg)
        }
        return result.stringValue ?? ""
    }

    private func buildInstallScript(pkgPaths: [String]) -> String {
        let functionDefinition = "install_pkg(){ path=\"$1\"; if [ -e \"$path\" ]; then if /usr/sbin/installer -pkg \"$path\" -target / >/dev/null 2>&1; then echo \"OK\"; else code=$?; echo \"FAIL:install failed ($code)\"; fi; else echo \"FAIL:not found\"; fi; }"
        var scriptParts: [String] = [functionDefinition]
        for path in pkgPaths {
            let esc = escapeForShell(path)
            scriptParts.append("install_pkg \"\(esc)\"")
        }
        return scriptParts.joined(separator: " ; ")
    }

    /// Runs all installations in one script so the user is asked for password only once.
    /// Returns one result per item in order (success or failure message).
    func installAll(items: [(path: String, isDMG: Bool)]) async throws -> [ItemResult] {
        guard !items.isEmpty else { return [] }
        var results: [ItemResult?] = Array(repeating: nil, count: items.count)
        var pkgTasks: [(path: String, itemIndex: Int, displayName: String)] = []
        var dmgMountsToDetach: [String] = []
        for (index, item) in items.enumerated() {
            if !item.isDMG {
                let name = URL(fileURLWithPath: item.path).lastPathComponent
                pkgTasks.append((path: item.path, itemIndex: index, displayName: name))
                continue
            }
            do {
                let mounted = try attachDMG(at: item.path)
                switch scanMountedDMG(at: mounted.mountPath) {
                case .packages(let pkgPaths, let mountPath):
                    dmgMountsToDetach.append(mountPath)
                    for pkgPath in pkgPaths {
                        let name = URL(fileURLWithPath: pkgPath).lastPathComponent
                        pkgTasks.append((path: pkgPath, itemIndex: index, displayName: name))
                    }
                case .installerApp(let appPath, let mountPath):
                    results[index] = .openedApp(appPath: appPath, mountPath: mountPath)
                case .openVolume(let mountPath):
                    results[index] = .openedVolume(mountPath)
                }
            } catch {
                results[index] = .failure(error.localizedDescription)
            }
        }

        var perItemFailures: [Int: [String]] = [:]
        var perItemSuccessCount: [Int: Int] = [:]
        if !pkgTasks.isEmpty {
            let script = buildInstallScript(pkgPaths: pkgTasks.map { $0.path })
            let output = try runPrivilegedScript(script, prompt: "Mac Pkg Installer needs your password to install packages.")
            let lines = output.components(separatedBy: CharacterSet.newlines)
            for (taskIndex, task) in pkgTasks.enumerated() {
                let rawLine = taskIndex < lines.count ? lines[taskIndex] : "FAIL:no output"
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if line == "OK" {
                    perItemSuccessCount[task.itemIndex, default: 0] += 1
                } else {
                    perItemFailures[task.itemIndex, default: []].append(task.displayName)
                }
            }
        }

        for (index, _) in items.enumerated() {
            if results[index] != nil {
                continue
            }
            if let failures = perItemFailures[index], !failures.isEmpty {
                let list = failures.joined(separator: ", ")
                results[index] = .failure("Failed packages: \(list)")
            } else {
                results[index] = .success
            }
        }

        for mountPath in dmgMountsToDetach {
            detachVolume(path: mountPath)
        }

        return results.map { $0 ?? .failure("Unknown failure.") }
    }

    func install(pkgPath: String) async throws {
        let results = try await installAll(items: [(path: pkgPath, isDMG: false)])
        if case .failure(let message) = results.first {
            throw InstallError.scriptError(message)
        }
    }

    /// Mounts a DMG, runs installer on any .pkg/.mpkg found at top level, then unmounts.
    /// If no package is found, opens the volume in Finder (volume stays mounted).
    func install(dmgPath: String) async throws {
        let results = try await installAll(items: [(path: dmgPath, isDMG: true)])
        if case .failure(let message) = results.first {
            throw InstallError.scriptError(message)
        }
    }
}

enum InstallError: LocalizedError {
    case scriptError(String)

    var errorDescription: String? {
        switch self {
        case .scriptError(let msg): return msg
        }
    }
}
