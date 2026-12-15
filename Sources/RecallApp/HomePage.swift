enum HomePage: CaseIterable, Identifiable {
    case today
    case search
    case claude
    case storage

    var id: Self { self }

    var title: String {
        switch self {
        case .today: "Today"
        case .search: "Search"
        case .claude: "What Claude sees"
        case .storage: "Storage"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .search: "magnifyingglass"
        case .claude: "eye"
        case .storage: "internaldrive"
        }
    }
}
