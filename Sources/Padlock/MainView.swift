import SwiftUI

/// Where Padlock's icon lives.
enum IconPlace: String, CaseIterable, Identifiable {
    case menuBar, dock, both
    var id: Self { self }
    var title: String {
        switch self {
        case .menuBar: return "Menu bar"
        case .dock: return "Dock"
        case .both: return "Both"
        }
    }
}

/// Padlock's one window: what's open, a place to drop folders, and the settings.
struct MainView: View {
    @ObservedObject var app: AppDelegate
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            dropArea.padding([.horizontal, .top], 20)
            Form {
                if !app.openFolders.isEmpty {
                    Section("Open now") {
                        ForEach(app.openFolders) { folder in
                            HStack {
                                Label(folder.name, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Show") { app.show(folder) }
                                Button("Lock") { app.close(folder, asking: true) }
                            }
                        }
                        if app.openFolders.count > 1 {
                            HStack { Spacer(); Button("Lock All") { app.lockAll() } }
                        }
                    }
                }
                Section("Settings") {
                    Picker("Show Padlock in", selection: $app.iconPlace) {
                        ForEach(IconPlace.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle(isOn: Binding(get: { app.fingerprintOnly }, set: { app.setFingerprintOnly($0) })) {
                        Text("Fingerprint only")
                        Text("Don’t accept your Mac login password.")
                    }
                    Toggle(isOn: Binding(get: { app.blockCopying }, set: { app.setBlockCopying($0) })) {
                        Text("Block copying")
                        Text(app.blockCopying
                            ? "iCloud and some backup apps may skip locked folders. Finder shows an “unexpected error” when a copy is blocked."
                            : "iCloud and some backup apps may skip locked folders.")
                    }
                    LabeledContent("Recovery key") {
                        if app.hasKey {
                            Button("Show…") { app.showKey() }
                        } else {
                            Text("Made when you lock your first folder").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: 420)
        .frame(minHeight: 450)
        .disabled(app.busy)
    }

    private var dropArea: some View {
        VStack(spacing: 10) {
            Image(systemName: app.openFolders.isEmpty ? "lock.fill" : "lock.open.fill")
                .font(.system(size: 30)).foregroundStyle(.tint).accessibilityHidden(true)
            Text(status).font(.headline)
            Text("Drop a folder here to lock it").foregroundStyle(.secondary)
            Button("Choose Folder…") { app.chooseFolder() }.padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(dropping ? 0.15 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(dropping ? Color.accentColor : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
        .dropDestination(for: URL.self) { urls, _ in
            app.receive(urls)
            return true
        } isTargeted: { dropping = $0 }
    }

    private var status: String {
        switch app.openFolders.count {
        case 0: return "Everything is locked"
        case 1: return "1 folder is open"
        default: return "\(app.openFolders.count) folders are open"
        }
    }
}
