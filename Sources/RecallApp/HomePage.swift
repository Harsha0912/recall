enum HomePage: CaseIterable, Identifiable {
    case today
    case search
    case claude

    var id: Self { self }

    var title: String {
        switch self {
        case .today: "Today"
        case .search: "Search"
        case .claude: "Claude"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .search: "magnifyingglass"
        case .claude: "eye"
        }
    }
}
