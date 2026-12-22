import Foundation

@MainActor func saveNotes(now: Date) throws { check("older code never saves notes", false) }
@MainActor func checkNotes(now: Date) throws { check("older code never checks notes", false) }
