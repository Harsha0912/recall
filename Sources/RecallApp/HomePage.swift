enum HomePage: CaseIterable, Identifiable {
    case today
    case search
    case storage

    var id: Self { self }

    var title: String {
        switch self {
        case .today: "Today"
        case .search: "Search"
        case .storage: "Storage"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .search: "magnifyingglass"
        case .storage: "internaldrive"
        }
    }
}
