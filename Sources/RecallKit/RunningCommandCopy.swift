import Darwin
import Foundation
import MachO

package struct RunningCommandCopy: Equatable, Sendable {
    package static let infoLimit = 1 << 20

    package let appPath: String
    package let build: AppBuildStamp?

    package static func current() -> RunningCommandCopy? {
        guard let image = runningImage() else { return nil }
        return resolve(executable: image.path, device: image.device, inode: image.inode)
    }

    package static func resolve(
        executable: String,
        device: UInt64,
        inode: UInt64
    ) -> RunningCommandCopy? {
        let file = URL(fileURLWithPath: executable)
        let macOS = file.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        let parts = executable.split(separator: "/", omittingEmptySubsequences: false)
        guard executable.hasPrefix("/"), parts.count > 1,
            !parts.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
            file.lastPathComponent == "recall", macOS.lastPathComponent == "MacOS",
            contents.lastPathComponent == "Contents", bundle.pathExtension == "app",
            [bundle, contents, macOS].allSatisfy({ kind(of: $0.path) == S_IFDIR })
        else { return nil }
        var info = stat()
        guard lstat(executable, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            UInt64(UInt32(bitPattern: info.st_dev)) == device, UInt64(info.st_ino) == inode,
            info.st_nlink == 1
        else { return nil }
        return RunningCommandCopy(appPath: bundle.path, build: stamp(in: contents))
    }

    private static func kind(of path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }

    private static func stamp(in contents: URL) -> AppBuildStamp? {
        let plist = contents.appendingPathComponent("Info.plist").path
        var info = stat()
        guard lstat(plist, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_size <= Self.infoLimit,
            let data = FileManager.default.contents(atPath: plist),
            let fields = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any]
        else { return nil }
        return AppBuildStamp(info: fields)
    }

    private static func runningImage() -> (path: String, device: UInt64, inode: UInt64)? {
        guard let header = _dyld_get_image_header(0), header.pointee.filetype == UInt32(MH_EXECUTE)
        else { return nil }
        let address = UInt64(UInt(bitPattern: header))
        var region = proc_regionwithpathinfo()
        let size = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        guard proc_pidinfo(getpid(), PROC_PIDREGIONPATHINFO, address, &region, size) == size,
            region.prp_prinfo.pri_address <= address,
            address < region.prp_prinfo.pri_address + region.prp_prinfo.pri_size
        else { return nil }
        let bytes = withUnsafeBytes(of: region.prp_vip.vip_path) { Array($0) }
        guard let end = bytes.firstIndex(of: 0), end > 0 else { return nil }
        let stat = region.prp_vip.vip_vi.vi_stat
        return (
            String(decoding: bytes[..<end], as: UTF8.self), UInt64(stat.vst_dev), stat.vst_ino
        )
    }
}
