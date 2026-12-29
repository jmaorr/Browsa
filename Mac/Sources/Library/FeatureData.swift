import BrowserCore
import SwiftUI

/// What a feature keeps on this Mac. Its code is a few hundred kilobytes at most and doesn't run while it's off;
/// what it has saved is what takes room, so that can be seen, and thrown away once the feature is off.
struct FeatureData {
    /// Only this feature's own files and folders. Never one that other features share.
    let files: [URL]

    private static func at(_ path: String) -> URL { AppFolders.support.appending(path: path) }

    static func of(_ id: String) -> FeatureData? {
        switch id {
        case "notes": FeatureData(files: [at("Browser/margin.json")])
        case "boosts": FeatureData(files: [at("Browser/boosts.json")])
        case "favorites": FeatureData(files: [at("more-favourites.json")])
        case Scratchpad.id: FeatureData(files: [NotePage.folder])
        // Easels
        default: nil
        }
    }

    /// Through each feature's own store, so nothing it still has in memory is written back.
    @MainActor static func delete(_ id: String, in library: Library) {
        switch id {
        case "notes": for n in library.margin.notes { library.margin.delete(n.id) }
        case "boosts": for b in BoostStore.shared.boosts { BoostStore.shared.remove(b.id) }
        case "favorites":
            for i in SavedFavorites.shared.items { _ = SavedFavorites.shared.remove(i.id) }
            for f in SavedFavorites.shared.folders { SavedFavorites.shared.removeFolder(f.id) }
        case Scratchpad.id: Scratchpad.shared.deleteAll(in: library)
        // Easels
        default: break
        }
    }

    /// Whether there's anything of the person's in it: an emptied list still has a file of a few bytes.
    @MainActor static func isEmpty(_ id: String, in library: Library) -> Bool {
        switch id {
        case "notes": library.margin.notes.isEmpty
        case "boosts": BoostStore.shared.boosts.isEmpty
        case "favorites": SavedFavorites.shared.items.isEmpty && SavedFavorites.shared.folders.isEmpty
        case Scratchpad.id: NotePage.isEmpty
        // Easels
        default: true
        }
    }

    /// In bytes. Nil when there's nothing.
    var size: Int? {
        var total = 0
        for f in files {
            guard let v = try? f.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey]) else { continue }
            if v.isDirectory == true {
                let all = FileManager.default.enumerator(at: f, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
                while let x = all?.nextObject() as? URL { total += (try? x.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0 }
            } else { total += v.totalFileAllocatedSize ?? 0 }
        }
        return total > 0 ? total : nil
    }
}

/// On a feature's page: how much it keeps here.
struct FeatureDataRow: View {
    @Environment(Browser.self) private var browser
    let id: String
    let title: String
    /// Only a feature that's off can have its data deleted: nothing is using it then.
    let isOn: Bool
    @State private var size: Int?
    @State private var isEmpty = true
    @State private var confirms = false

    var body: some View {
        if let data = FeatureData.of(id) {
            HStack(spacing: 12) {
                Image(systemName: "internaldrive").font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
                Text("On this Mac").font(.system(size: 13, weight: .medium))
                Spacer()
                Group {
                    if let size, !isEmpty { Text(Int64(size), format: .byteCount(style: .file)) } else { Text("Nothing saved") }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                if !isOn, !isEmpty { Button("Delete…") { confirms = true }.controlSize(.small) }
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
            .task { await measure(data) }
            .confirmationDialog(Text("Delete everything \(title) has saved?"), isPresented: $confirms) {
                Button("Delete", role: .destructive) {
                    FeatureData.delete(id, in: browser.library)
                    Task { await measure(data) }
                }
            } message: { Text("This can’t be undone.") }
        }
    }

    private func measure(_ data: FeatureData) async {
        isEmpty = FeatureData.isEmpty(id, in: browser.library)
        size = await Task.detached { data.size }.value
    }
}
