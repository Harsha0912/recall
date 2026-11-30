import Foundation

enum SearchPageFiles {
    static let bundleName = "Recall_RecallServer.bundle"
    static let folderName = "SearchPage"

    static let contentTypes = [
        "html": "text/html; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
    ]

    static let folder: URL? = findFolder(
        near: searchPlaces(binary: Bundle.main.executableURL?.resolvingSymlinksInPath())
    )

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

    static func allNames(in folder: URL? = folder) -> [String] {
        guard let folder,
            let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return [] }
        return names.filter { file(named: $0, in: folder) != nil }.sorted()
    }

    static func findFolder(near places: [URL]) -> URL? {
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

    private final class BundleMarker {}
}
