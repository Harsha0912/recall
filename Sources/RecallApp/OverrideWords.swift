enum OverrideWords {
    static let list = "System & App Protection Override"
    static let everyApp = "Override System Protections"
    static let someApps = "Choose Apps"
    static let menu = "Reads Only the Apps You Chose…"
    static let some = "Only some apps"

    static let before =
        "macOS calls this \(list). Choose “\(everyApp)” so Recall can read every app. macOS has no "
        + "read-only choice, so its five warnings describe full control of your Mac. With "
        + "“\(someApps)”, Recall reads only the apps you pick. macOS asks for your password, and "
        + "shows a blue sign in the menu bar while Recall reads your screen."

    static let partial =
        "Recall can read only the apps you chose, and macOS may ask you again every day. To search "
        + "text from every app, allow all apps."

    static func steps(name: String, folder: String, removesFirst: Bool) -> [String] {
        let remove = ["Select \(name) in the list and click −."]
        let add = [
            "Click + and choose \(name). Not there? Click Choose App…, then choose \(name) in "
                + "\(folder) and click Add.",
            "Click “\(everyApp)”, not the blue “\(someApps)”.",
            "Click OK on all five warnings. Scroll down for the last ones.",
            "Click “Allow \(list)”.",
        ]
        return removesFirst ? remove + add : add
    }

    static func detail(name: String, removesFirst: Bool) -> String {
        removesFirst
            ? "macOS asks for your password. \(name) can’t read any text until you finish."
            : "This is for Accessibility. macOS asks for your password. Already in the list? Select "
                + "\(name), click −, then add it again."
    }
}
