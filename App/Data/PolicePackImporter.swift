import Foundation

/// police_pack.zip 导入：白名单取文件 → 流式解到 staging → 校验 manifest → 原子替换。
/// 上游包是 ZIP_STORED，2 GB 基本是纯拷贝，速度取决于 U 盘/文件 App 的读速。
final class PolicePackImporter {

    struct Status {
        var fraction: Double
        var message: String
    }

    enum ImportError: LocalizedError {
        case notEnoughSpace(needed: Int64, free: Int64)
        case missingFiles([String])
        case invalidManifest
        case emptyArchive
        case corruptEntries(Int)

        var errorDescription: String? {
            switch self {
            case .notEnoughSpace(let needed, let free):
                return "空间不足：需要约 \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file))，当前可用 \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file))"
            case .missingFiles(let names):
                return "压缩包缺少文件：\(names.joined(separator: "、"))"
            case .invalidManifest:
                return "manifest.json 校验失败（不是 police 资源包）"
            case .emptyArchive:
                return "压缩包里没有可导入的文件"
            case .corruptEntries(let size):
                return "dct.entries.bin 解压后大小异常（\(size) 字节，不是 12 的倍数），请重试导入"
            }
        }
    }

    static let requiredFiles = ["manifest.json", "fp_index.bin", "subtitles.sqlite",
                                "dct.entries.bin", "dct.packets.bin"]
    static let optionalFiles = ["spectral.entries.bin", "spectral.packets.bin"]
    static var allowedFiles: Set<String> { Set(requiredFiles + optionalFiles) }

    // MARK: - 路径

    static var appSupport: URL {
        (try? FileManager.default.url(for: .applicationSupportDirectory,
                                      in: .userDomainMask,
                                      appropriateFor: nil,
                                      create: true))
        ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    static var packsRoot: URL { appSupport.appendingPathComponent("packs", isDirectory: true) }
    static var policeDir: URL { packsRoot.appendingPathComponent("police", isDirectory: true) }
    private static var stagingDir: URL { packsRoot.appendingPathComponent("police.importing", isDirectory: true) }

    static func isInstalled() -> Bool {
        let fm = FileManager.default
        for name in requiredFiles {
            let path = policeDir.appendingPathComponent(name).path
            guard fm.fileExists(atPath: path),
                  let attrs = try? fm.attributesOfItem(atPath: path),
                  let size = attrs[.size] as? NSNumber,
                  size.intValue > 0 else {
                return false
            }
        }
        return true
    }

    static func manifestInfo() -> (tracks: Int, cues: Int)? {
        let url = policeDir.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return (object["tracks"] as? Int ?? 0, object["cues"] as? Int ?? 0)
    }

    // MARK: - 固定落盘目录（免文件选择器）

    /// 用户在「文件 App → 我的 iPad → 字幕」里能看到的目录
    static var documentsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// 约定文件名（任选其一放 Documents 根目录）
    static let droppedZipNames = ["police-pack.zip", "GTA6PolicePack.zip", "police.zip"]

    static var droppedZip: URL? {
        let fm = FileManager.default
        for name in droppedZipNames {
            let url = documentsDir.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) { return url }
        }
        if let items = try? fm.contentsOfDirectory(at: documentsDir, includingPropertiesForKeys: nil) {
            return items.first { $0.pathExtension.lowercased() == "zip" }
        }
        return nil
    }

    /// 也可以直接放一个解压好的 police 文件夹
    static var droppedFolder: URL? {
        let url = documentsDir.appendingPathComponent("police", isDirectory: true)
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("manifest.json").path) ? url : nil
    }

    /// 把 Documents/police 直接搬成正式安装目录（无需解压，秒完成）
    @discardableResult
    static func installFromDroppedFolder() throws -> Bool {
        guard let src = droppedFolder else { return false }
        let fm = FileManager.default
        try fm.createDirectory(at: packsRoot, withIntermediateDirectories: true)
        if fm.fileExists(atPath: policeDir.path) { try fm.removeItem(at: policeDir) }
        try fm.copyItem(at: src, to: policeDir)
        try? fm.removeItem(at: src)
        return true
    }

    // MARK: - 导入

    func importPack(from url: URL, progress: @escaping (Status) -> Void) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        let reader = try ZipReader(url: url)

        // 只取白名单里的文件名（上游包可能是平铺，也可能嵌在一层目录里）
        let selected = reader.entries.filter { Self.allowedFiles.contains($0.fileName) && !$0.fileName.isEmpty }
        guard !selected.isEmpty else { throw ImportError.emptyArchive }

        let totalBytes = selected.reduce(UInt64(0)) { $0 + max($1.uncompressedSize, $1.compressedSize) }
        let needed = Int64(totalBytes) + (Int64(300) << 20)
        try checkFreeSpace(needed: needed)

        try? fm.removeItem(at: Self.stagingDir)
        try fm.createDirectory(at: Self.stagingDir, withIntermediateDirectories: true)

        var done: UInt64 = 0
        do {
            for entry in selected {
                let target = Self.stagingDir.appendingPathComponent(entry.fileName)
                try reader.extract(entry, to: target)
                done += max(entry.uncompressedSize, entry.compressedSize)
                progress(Status(fraction: min(0.98, Double(done) / Double(max(totalBytes, 1))),
                                message: "正在解压 \(entry.fileName)"))
            }
        } catch {
            // 失败时清掉半成品，别让下一次“已安装”判断误判
            try? fm.removeItem(at: Self.stagingDir)
            throw error
        }

        // 校验
        let missing = Self.requiredFiles.filter {
            !fm.fileExists(atPath: Self.stagingDir.appendingPathComponent($0).path)
        }
        guard missing.isEmpty else {
            try? fm.removeItem(at: Self.stagingDir)
            throw ImportError.missingFiles(missing)
        }

        // dct.entries.bin 必须是 12 字节/条，长度不整除就是解压坏了
        let dctURL = Self.stagingDir.appendingPathComponent("dct.entries.bin")
        if let attrs = try? fm.attributesOfItem(atPath: dctURL.path),
           let size = (attrs[.size] as? NSNumber)?.intValue {
            if size % 12 != 0 {
                try? fm.removeItem(at: Self.stagingDir)
                throw ImportError.corruptEntries(size)
            }
        }

        if let manifestData = try? Data(contentsOf: Self.stagingDir.appendingPathComponent("manifest.json")),
           let object = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any] {
            if let id = object["id"] as? String, id != "police" {
                throw ImportError.invalidManifest
            }
        }

        progress(Status(fraction: 0.99, message: "正在启用扩展包…"))

        // 原子替换（同卷 move 是原子的）
        if fm.fileExists(atPath: Self.policeDir.path) {
            try fm.removeItem(at: Self.policeDir)
        }
        try fm.createDirectory(at: Self.packsRoot, withIntermediateDirectories: true)
        try fm.moveItem(at: Self.stagingDir, to: Self.policeDir)

        // 2 GB 数据不要进 iCloud 备份
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var dir = Self.policeDir
        try? dir.setResourceValues(values)

        progress(Status(fraction: 1.0, message: "导入完成"))
    }

    static func remove() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: policeDir.path) {
            try fm.removeItem(at: policeDir)
        }
        if fm.fileExists(atPath: stagingDir.path) {
            try? fm.removeItem(at: stagingDir)
        }
    }

    // MARK: - 空间

    private func checkFreeSpace(needed: Int64) throws {
        let root = Self.appSupport
        guard let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = values.volumeAvailableCapacityForImportantUsage else {
            return
        }
        if free < needed {
            throw ImportError.notEnoughSpace(needed: needed, free: free)
        }
    }
}
