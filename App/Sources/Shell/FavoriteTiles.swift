import SwiftUI
import BrowserCore
import Suggest

/// The favourites, as tiles without labels, four across, in the style of the Mac sidebar's grid. One
/// view for the sidebar, the tab gallery, the new tab sheet and the start page.
///
/// - A tile is lit while its own tab (the one it opened, `favoriteID`) is the current tab.
/// - Tap: the Mac's rule (`BrowserState.open(_:)`): the tile's tab, else a tab on that address, else
///   a new tab the tile owns.
/// - Long press: Open in New Tab, Copy Link, Rename, Move to Pinned, Move to Today, Remove. Drag a
///   tile to reorder.
/// - VoiceOver reads each tile's name, since the tile shows only the site's icon.
struct FavoriteTiles: View {
    @Environment(BrowserState.self) private var browser
    /// A small heading above the grid ("Favourites" in the new tab sheet).
    var title: String? = nil
    /// One scrolling row of small icons, for the new tab sheet while you type.
    var compact = false
    /// At most this many rows, with "Show All" for the rest (nil: every tile).
    var maxRows: Int? = nil
    /// Runs after a tile opened something, so the surface it's on can get out of the way.
    var onOpened: () -> Void = {}
    /// What tapping a tile does instead of opening it here. The gallery uses it to zoom into the
    /// tile's tab before it becomes current, as it does for cards.
    var onSelect: ((Favorite) -> Void)? = nil
    /// Told where each tile is, in window coordinates, for the gallery's zoom.
    var onTileFrame: ((Favorite, CGRect) -> Void)? = nil

    static let tileCornerRadius: CGFloat = 14

    @State private var renaming: Favorite?
    @State private var renameText = ""
    @State private var showsAll = false
    @ScaledMetric(relativeTo: .body) private var tileHeight: CGFloat = 56
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 28

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)

    var body: some View {
        let all = browser.sortedFavorites
        let limit = maxRows.map { $0 * columns.count }
        let cut = !compact && !showsAll && limit.map { all.count > $0 } == true
        let favorites = cut ? Array(all.prefix(limit!)) : all
        if !all.isEmpty {
            Group {
                if compact {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(favorites) { fav in
                                tile(fav).frame(width: tileHeight)
                            }
                        }
                    }
                    .transition(.opacity)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        if let title {
                            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: columns, spacing: 8) {
                            ReorderableItems(items: favorites, move: reorder) { tile($0) }
                        }
                        .reorders(Favorite.self, move: reorder)
                        if cut || (showsAll && limit.map { all.count > $0 } == true) {
                            Button { withAnimation(Motion.snappy) { showsAll.toggle() } } label: {
                                Text(showsAll ? "Show Fewer" : "Show All \(all.count)")
                                    .font(.footnote.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .alert("Rename Favourite", item: $renaming) { fav in
                TextField("Name", text: $renameText)
                Button("Save") { browser.renameFavorite(fav, to: renameText) }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func tile(_ fav: Favorite) -> some View {
        let lit = browser.isLit(fav)
        let isWatched = onTileFrame != nil
        return Button {
            if let onSelect {
                onSelect(fav)
            } else {
                browser.open(fav)
                onOpened()
            }
        } label: {
            FaviconView(url: fav.url, size: iconSize)
                .frame(maxWidth: .infinity, minHeight: tileHeight)
                .background(lit ? AnyShapeStyle(TabRow.selectedFill) : AnyShapeStyle(.primary.opacity(0.06)),
                            in: .rect(cornerRadius: Self.tileCornerRadius, style: .continuous))
                .shadow(color: .black.opacity(lit ? TabRow.selectedShadow * 2 : 0), radius: 3, y: 1)
                .contentShape(.rect(cornerRadius: Self.tileCornerRadius, style: .continuous))
                .onGeometryChange(for: CGRect?.self) { isWatched ? $0.frame(in: .global) : nil } action: {
                    if let frame = $0 { onTileFrame?(fav, frame) }
                }
        }
        .buttonStyle(.plain)
        .contextMenu { menu(fav) }
        .accessibilityLabel(fav.displayName)
        .accessibilityValue(lit ? "Current tab" : "")
        .accessibilityAddTraits(lit ? .isSelected : [])
    }

    @ViewBuilder private func menu(_ fav: Favorite) -> some View {
        Button("Open in New Tab", systemImage: "plus.square.on.square") {
            browser.newTab(url: fav.url, source: .bookmark, asNewTab: true)
            onOpened()
        }
        Button("Copy Link", systemImage: "link") {
            browser.copyToPasteboard(fav.url)
            browser.showToast("Link copied")
        }
        Button("Rename", systemImage: "pencil") {
            renameText = fav.displayName
            renaming = fav
        }
        if !browser.currentSpace.isPrivate {
            Button("Move to Pinned", systemImage: "pin") {
                withAnimation(Motion.snappy) { browser.moveOut(fav, toPinned: true) }
            }
            Button("Move to Today", systemImage: "square.on.square") {
                withAnimation(Motion.snappy) { browser.moveOut(fav, toPinned: false) }
            }
        }
        Divider()
        Button("Remove", systemImage: "star.slash", role: .destructive) {
            withAnimation(Motion.snappy) { browser.removeFavorite(fav) }
        }
    }

    /// A drag between tiles: each moved tile goes just before the one it was dropped on, in order.
    private func reorder(_ ids: [UUID], before target: UUID?) {
        withAnimation(Motion.snappy) {
            for id in ids {
                // Looked up each time: every move renumbers the list.
                guard let fav = browser.favorites.first(where: { $0.id == id }) else { continue }
                browser.moveFavorite(fav, before: target.flatMap { t in browser.favorites.first { $0.id == t } })
            }
        }
    }
}
