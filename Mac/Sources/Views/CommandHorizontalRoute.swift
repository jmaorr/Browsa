import Foundation

/// ⌘K only: Search or Library.
enum CommandPlace: String, CaseIterable, Equatable {
    case search = "Search", library = "Library"
    var symbol: String { self == .search ? "magnifyingglass" : "books.vertical" }
}

enum CommandHorizontalRoute: Equatable {
    case toolRow
    case place(CommandPlace)
    /// Leave the key to the field, or to the existing non-⌘K tool-row handler.
    case fallback
}

/// Owns the priority between ⌘K's chip row and its Search/Library switch. In particular, once ↓
/// has highlighted a chip, horizontal arrows must not jump straight to the place switch.
func commandHorizontalRoute(isCommands: Bool, place: CommandPlace, toolRowFocused: Bool,
                            delta: Int) -> CommandHorizontalRoute {
    if isCommands, toolRowFocused { return .toolRow }
    guard isCommands else { return .fallback }
    let destination: CommandPlace = delta < 0 ? .search : .library
    return destination == place ? .fallback : .place(destination)
}
