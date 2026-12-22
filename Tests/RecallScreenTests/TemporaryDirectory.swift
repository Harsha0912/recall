import Foundation
import RecallTestFolders

extension FileManager {
    var temporaryDirectory: URL { TestRunFolder.url }
}
