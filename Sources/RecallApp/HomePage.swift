enum HomePage: CaseIterable, Identifiable {
    case today
    case reading
    case search

    var id: Self { self }

    var title: String {
        switch self {
        case .today: "Today"
        case .reading: "Reading"
        case .search: "Search"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .reading: "book"
        case .search: "magnifyingglass"
        }
    }
}
