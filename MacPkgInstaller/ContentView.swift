import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var viewModel = PackageInstallerViewModel()
    
    var body: some View {
        VStack(spacing: 0) {
            // Header
            headerView
            
            Divider()
            
            // Main content: drop zone + list
            HSplitView {
                // Left: drop zone
                dropZoneView
                    .frame(minWidth: 220, maxWidth: 280)
                
                Divider()
                
                // Right: package list and actions
                listView
                    .frame(minWidth: 260)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            
            Divider()
            
            // Footer: status + install button
            footerView
        }
        .background(Color(NSColor.windowBackgroundColor))
        .onReceive(NotificationCenter.default.publisher(for: .clearPackageList)) { _ in
            viewModel.clearAll()
        }
        .alert(item: $viewModel.deletePrompt) { prompt in
            let names = prompt.items.map { $0.lastPathComponent }
            let previewLimit = 5
            let preview = names.prefix(previewLimit).joined(separator: "\n")
            let extraCount = names.count - min(names.count, previewLimit)
            let message = extraCount > 0
                ? "Move these files to the Trash?\n\(preview)\n…and \(extraCount) more."
                : "Move these files to the Trash?\n\(preview)"
            return Alert(
                title: Text("Delete installer files?"),
                message: Text(message),
                primaryButton: .destructive(Text("Move to Trash")) {
                    viewModel.confirmDeleteInstallers(urls: prompt.items)
                },
                secondaryButton: .cancel(Text("Keep Files"))
            )
        }
    }
    
    private var headerView: some View {
        HStack {
            Image(systemName: "shippingbox.fill")
                .font(.title2)
                .foregroundStyle(.blue)
            Text("Pkg Installer")
                .font(.title2)
                .fontWeight(.semibold)
            Spacer()
            Menu {
                Toggle("Ask to delete installers", isOn: $viewModel.askToDeleteInstallers)
                Toggle("Auto-open installer apps from DMGs", isOn: $viewModel.autoOpenInstallerApps)
                Toggle("Auto-eject DMGs when possible", isOn: $viewModel.autoEjectDMGs)
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.title3)
            }
            .menuStyle(.borderlessButton)
            .help("Options")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
    
    private var dropZoneView: some View {
        VStack(spacing: 16) {
            Text("Drop packages here")
                .font(.headline)
                .foregroundStyle(.secondary)
            
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 48))
                .foregroundStyle(.blue.opacity(0.7))
            
            Text("or")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
            
            Button("Choose Files…") {
                viewModel.openFilePanel()
            }
            .buttonStyle(.borderedProminent)
            
            Text("Supports .pkg, .mpkg, and .dmg")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: $viewModel.isDropTargeted) { providers in
            viewModel.handleDrop(providers: providers)
        }
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(viewModel.isDropTargeted ? Color.blue.opacity(0.12) : Color(NSColor.controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(viewModel.isDropTargeted ? Color.blue : Color.clear, lineWidth: 2)
                )
        )
        .padding(16)
    }
    
    private var listView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Packages to install")
                    .font(.headline)
                Spacer()
                if !viewModel.packages.isEmpty {
                    Button("Remove All", role: .destructive) {
                        viewModel.clearAll()
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            
            if viewModel.packages.isEmpty {
                Text("No packages added yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $viewModel.selectedIds) {
                    ForEach(viewModel.packages) { pkg in
                        HStack {
                            Image(systemName: iconName(for: pkg.url.pathExtension))
                                .foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pkg.displayName)
                                    .lineLimit(1)
                                Text(pkg.url.path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                statusDetailView(for: pkg.status)
                            }
                            Spacer()
                            trailingControls(for: pkg)
                        }
                        .tag(pkg.id)
                        .contextMenu {
                            Button("Remove") {
                                viewModel.remove(pkg)
                            }
                            .disabled(viewModel.isInstalling && {
                                if case .installing = pkg.status { return true }
                                return false
                            }())
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .padding(.bottom, 8)
    }
    
    private var footerView: some View {
        HStack {
            Text(viewModel.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("Install All") {
                viewModel.installAll()
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.packages.isEmpty || viewModel.isInstalling)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func iconName(for ext: String) -> String {
        switch ext.lowercased() {
        case "dmg": return "externaldrive.fill"
        case "mpkg": return "folder.fill"
        default: return "doc.fill"
        }
    }

    @ViewBuilder
    private func statusDetailView(for status: PackageStatus) -> some View {
        switch status {
        case .failed(let message):
            Text(message)
                .font(.caption2)
                .foregroundStyle(.red)
                .lineLimit(1)
        case .openedVolume(let path):
            let name = URL(fileURLWithPath: path).lastPathComponent
            Text("Opened volume: \(name)")
                .font(.caption2)
                .foregroundStyle(.orange)
                .lineLimit(1)
        case .openedApp(let appPath, _):
            let name = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
            Text("Opened installer: \(name) (if blocked, right-click Open)")
                .font(.caption2)
                .foregroundStyle(.orange)
                .lineLimit(1)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func trailingControls(for pkg: PackageItem) -> some View {
        switch pkg.status {
        case .installing:
            ProgressView()
                .scaleEffect(0.8)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        case .openedVolume(let path):
            HStack(spacing: 8) {
                Button("Open") {
                    viewModel.openVolume(path: path)
                }
                .buttonStyle(.borderless)
                Button("Eject") {
                    viewModel.ejectVolume(path: path)
                }
                .buttonStyle(.borderless)
                Image(systemName: "arrow.up.right.square")
                    .foregroundStyle(.orange)
            }
        case .openedApp(let appPath, let mountPath):
            HStack(spacing: 8) {
                Button("Open Installer") {
                    viewModel.openInstallerAppManually(path: appPath)
                }
                .buttonStyle(.borderless)
                Button("Open Volume") {
                    viewModel.openVolume(path: mountPath)
                }
                .buttonStyle(.borderless)
            }
        case .pending:
            Button("Remove") {
                viewModel.remove(pkg)
            }
            .buttonStyle(.borderless)
        }
    }
}

#Preview {
    ContentView()
        .frame(width: 600, height: 450)
}
