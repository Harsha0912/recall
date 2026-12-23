import Foundation
import RecallCore

package enum ListGiver {
    package static func give(
        database: RecallDatabase,
        files: LazyMediaFiles,
        until: Date,
        apps: (Date, Date) -> VisibleApps
    ) throws -> Int {
        let store = try CoverageStore(main: files.store())
        var given = 0
        for segment in try database.video.segments(from: .distantPast, to: until)
        where segment.endedAt < until {
            guard case .page(var page) = store.page(forWitness: segment.file), page.movie != nil,
                !page.isLocalOnly
            else { continue }
            var changed = 0
            for index in page.slots.indices {
                guard case .fresh = page.slots[index].state, page.slots[index].apps == nil else {
                    continue
                }
                page.slots[index].apps = apps(page.slots[index].start, page.slots[index].end)
                changed += 1
            }
            guard changed > 0 else { continue }
            page.attribution = .captureFilter
            try page.check()
            try FileManager.default.removeItem(at: store.sealed.folder.url(for: page.path))
            try store.write(page)
            given += changed
        }
        return given
    }
}
