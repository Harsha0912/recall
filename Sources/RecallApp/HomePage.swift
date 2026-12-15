enum HomePage: CaseIterable, Identifiable {
    case today
    case search

    var id: Self { self }

    var title: String {
        switch self {
        case .today: "Today"
        case .search: "Search"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .search: "magnifyingglass"
        }
    }
}
