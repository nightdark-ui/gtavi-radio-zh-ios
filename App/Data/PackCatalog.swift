import Foundation

struct PackSpec {
    let id: String
    let name: String
    let dir: URL
    /// 0 = 背景（电台/音乐），1 = NPC，2 = 警用电台（不进 mmap 索引，走 attach_police）
    let role: Int32
    let conversations: URL?  // GSCNV1 上下文库（仅 npc）
}

/// 资源包发现：
/// - 基础包（radio/music/npc）直接躺在 App bundle 里，只读、可 mmap、可只读 SQLite，
///   不需要像 Android 那样先复制 195 MB 到 filesDir；
/// - 警用包（police）是 App 内导入的 2 GB 扩展包，放在 Application Support/packs/police。
enum PackCatalog {
    static func displayName(_ id: String) -> String {
        switch id {
        case "radio": return "电台节目"
        case "music": return "电台音乐"
        case "npc":   return "本地人 NPC"
        case "police": return "警用电台"
        default: return id
        }
    }

    static func discover(settings: Settings) -> [PackSpec] {
        var out: [PackSpec] = []

        if let base = Bundle.main.url(forResource: "packs", withExtension: nil) {
            let wanted: [(String, Bool, Int32)] = [
                ("radio", settings.enableRadio, 0),
                ("music", settings.enableMusic, 0),
                ("npc",   settings.enableNpc,   1),
            ]
            for (id, enabled, role) in wanted where enabled {
                let dir = base.appendingPathComponent(id)
                guard isBundlePackValid(dir) else {
                    NSLog("[gs] pack %@ missing or incomplete at %@", id, dir.path)
                    continue
                }
                let conv = dir.appendingPathComponent("conversations.bin")
                let convURL = FileManager.default.fileExists(atPath: conv.path) ? conv : nil
                out.append(PackSpec(id: id, name: displayName(id), dir: dir, role: role, conversations: convURL))
            }
        } else {
            NSLog("[gs] bundle has no packs folder")
        }

        // 警用包永远排在最后（lib_index = 常规库数量），字幕库才能对上号
        if settings.enablePolice, isPoliceValid(PolicePackImporter.policeDir) {
            out.append(PackSpec(id: "police",
                                name: displayName("police"),
                                dir: PolicePackImporter.policeDir,
                                role: 2,
                                conversations: nil))
        }

        return out
    }

    static func isBundlePackValid(_ dir: URL) -> Bool {
        for name in ["fp_index.bin", "subtitles.sqlite"] where !fileHasBytes(dir.appendingPathComponent(name)) {
            return false
        }
        return true
    }

    static func isPoliceValid(_ dir: URL) -> Bool {
        for name in ["fp_index.bin", "subtitles.sqlite", "dct.entries.bin", "dct.packets.bin"] {
            if !fileHasBytes(dir.appendingPathComponent(name)) { return false }
        }
        return true
    }

    private static func fileHasBytes(_ url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return false }
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        return size > 0
    }
}
