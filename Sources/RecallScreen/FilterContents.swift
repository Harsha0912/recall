struct FilterContents: Equatable, Sendable {
    var apps: Set<Int32>
    var exceptions: Set<UInt32>
    var isWindowByWindow: Bool

    func shows(windowID: UInt32, processID: Int32) -> Bool {
        apps.contains(processID) != exceptions.contains(windowID)
    }
}

extension CaptureFilterPlan {
    static var canNameWindows: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    var isWindowByWindow: Bool { !windowByWindow.isEmpty }

    var witnessedProcessIDs: Set<Int32> { streamProcessIDs.union(windowByWindow) }

    var contents: FilterContents {
        FilterContents(
            apps: streamProcessIDs,
            exceptions: exceptedWindowIDs.union(shownWindows.keys).union(ownWindows.keys),
            isWindowByWindow: isWindowByWindow
        )
    }

    func allows(windowID: UInt32, processID: Int32) -> Bool {
        if ownWindows[windowID] != nil { return processID == ownProcessID }
        if windowByWindow.contains(processID) { return shownWindows[windowID] == processID }
        return includedProcessIDs.contains(processID) && shownWindows[windowID] == nil
            && !exceptedWindowIDs.contains(windowID)
    }

    func names(_ windowID: UInt32, of processID: Int32?) -> Bool {
        guard let processID, let owner = shownWindows[windowID] else { return false }
        return owner == processID
    }

    func fits(childWindows: Bool) -> Bool {
        if childWindows { return !isWindowByWindow }
        return exceptedWindowIDs.isEmpty && (isWindowByWindow || browserProcessIDs.isEmpty)
    }

    func couldNameWindows(owners: [UInt32: Int32]) -> Bool {
        !browserProcessIDs.isEmpty && localOnlyBrowserWindows.isEmpty
            && exceptedWindowIDs.allSatisfy { window in
                owners[window].map(browserProcessIDs.contains) ?? false
            }
    }

    func namedChange(from shown: CaptureFilterPlan) -> StreamChange {
        if changesWay(from: shown)
            || shown.shownWindows.contains(where: { shownWindows[$0.key] != $0.value })
            || !exceptedWindowIDs.isSubset(of: shown.exceptedWindowIDs)
            || !leftOutProcessIDs.isDisjoint(with: shown.streamProcessIDs)
            || !Set(shown.ownWindows.keys).isSubset(of: ownWindows.keys)
        {
            return .tightens
        }
        if !streamProcessIDs.isSubset(of: shown.streamProcessIDs)
            || !shownWindowIDs.isSubset(of: shown.shownWindowIDs)
            || !shown.exceptedWindowIDs.isSubset(of: exceptedWindowIDs)
            || !Set(ownWindows.keys).isSubset(of: shown.ownWindows.keys)
        {
            return .widens
        }
        return shown.ownWindows == ownWindows ? .none : .refreshesEvidence
    }

    private func changesWay(from shown: CaptureFilterPlan) -> Bool {
        if !windowByWindow.isDisjoint(with: shown.streamProcessIDs) { return true }
        guard isWindowByWindow != shown.isWindowByWindow else { return false }
        let listing = isWindowByWindow ? shown : self
        return !listing.exceptedWindowIDs.isEmpty || !listing.browserProcessIDs.isEmpty
    }

    func keepingClosed(
        shownBy inUse: CaptureFilterPlan,
        listed: [UInt32: Int32]
    ) -> CaptureFilterPlan {
        guard !listed.isEmpty else { return self }
        var kept = self
        for (window, owner) in inUse.shownWindows
        where listed[window] == nil && windowByWindow.contains(owner) {
            kept.shownWindows[window] = owner
        }
        return kept
    }
}
