# Page the search panel as you scroll instead of showing a fixed 40

The search panel used to show at most 40 rows. It now asks for the next 40 when a row within 15 of the end appears, when the arrow keys reach it, or when someone clicks "Show more". Rows already shown never move.

Latest moments read newest first from the screen and speech tables, each continuing after the last time and row it returned. The end time is fixed when the first page loads, so new recordings do not shift the list. Ties go screen first, then the newer row. Repeated screens and speech fold together only within the last 120 rows of their kind, which is the window the first page always used.

Typed searches keep the first page exactly as before. Each later page runs the same ranking again, deeper, and adds the rows it has not shown yet. This keeps one ranking for every page and leaves `SearchService` unchanged. A row that ranks higher only at the deeper level is added below. The list ends when two deeper runs find the same number of candidates.

The cost is time. Each typed page reads the whole ranking up to its depth, so pages get slower the further you scroll. On synthetic data with 10,800 screens, on a busy machine, a keyword page took about 0.35 s near row 80 and 2 to 5 s past row 600. Latest moments pages stayed under about 0.5 s at every depth.

A page is dropped if the search changes or the panel loses access before it arrives. A failed page shows "Try again" and does not retry by itself.

See `PanelSearch.swift`, `SearchPanelModel.swift`, `RecentPage.swift`, `PanelPagingTests.swift` and `RecentPageTests.swift`.
