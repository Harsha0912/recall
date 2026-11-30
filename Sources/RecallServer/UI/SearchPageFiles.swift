import Foundation

/// The search page's HTML, CSS and JavaScript files, which SwiftPM copies
/// into `Recall_RecallServer.bundle` next to the program.
///
/// We look the bundle up ourselves instead of using SwiftPM's
/// `Bundle.module`. That generated code only looks next to the app bundle
/// or in this checkout's `.build` folder, and stops the program when it
/// finds neither. Recall.app keeps the bundle in `Contents/Resources`
/// (`scripts/build-app.sh` copies it there), so we try these places:
///
/// - `swift run`: the bundle sits next to the binary in `.build/debug`.
/// - Recall.app: the binaries are in `Contents/MacOS`, the bundle in
///   `Contents/Resources`, so `../Resources` from the binary.
/// - `swift test`: next to the test bundle, also in `.build/debug`.
///
/// The files hold no captured data, only the page itself.
enum SearchPageFiles {
    static let bundleName = "Recall_RecallServer.bundle"
    static let folderName = "SearchPage"

    /// Only these kinds of file are served, each with its content type.
    static let contentTypes = [
        "html": "text/html; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
    ]

    /// The folder with the page's files, or nil when the bundle is missing.
    static let folder: URL? = findFolder(
        near: searchPlaces(binary: Bundle.main.executableURL?.resolvingSymlinksInPath())
    )

    /// The bytes and content type of one file, such as `app.js`. Nil for a
    /// name that is not a plain file name of a served kind, so a path like
    /// `../server-token` can never reach the disk.
    static func file(named name: String, in folder: URL? = folder) -> (Data, String)? {
        guard name.wholeMatch(of: /[a-z][a-z0-9-]*\.(html|css|js)/) != nil,
            let folder,
            let type = contentTypes[URL(fileURLWithPath: name).pathExtension],
            let data = try? Data(contentsOf: folder.appendingPathComponent(name))
        else {
            return nil
        }
        return (data, type)
    }

    /// Every served file in the folder. Tests use it to check them all.
    static func allNames(in folder: URL? = folder) -> [String] {
        guard let folder,
            let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return [] }
        return names.filter { file(named: $0, in: folder) != nil }.sorted()
    }

    /// The first `SearchPage` folder found in a bundle in one of `places`.
    static func findFolder(near places: [URL]) -> URL? {
        // SwiftPM writes a flat bundle today. Contents/Resources is the
        // usual layout of a macOS bundle, so we accept that too.
        let insides = [folderName, "Contents/Resources/\(folderName)"]
        for place in places {
            let bundle = place.appendingPathComponent(bundleName)
            for inside in insides {
                let folder = bundle.appendingPathComponent(inside)
                if FileManager.default.fileExists(atPath: folder.path) {
                    return folder
                }
            }
        }
        return nil
    }

    /// The folders that may hold the bundle, in the order we try them, for
    /// the program at `binary`.
    static func searchPlaces(binary: URL?) -> [URL] {
        var places: [URL] = []
        if let binary {
            let folder = binary.deletingLastPathComponent()
            places.append(folder)
            places.append(folder.deletingLastPathComponent().appendingPathComponent("Resources"))
        }
        if let resources = Bundle.main.resourceURL {
            places.append(resources)
        }
        places.append(Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent())
        return places
    }

    /// A class in this module, so `Bundle(for:)` finds the code it lives in.
    private final class BundleMarker {}
}
