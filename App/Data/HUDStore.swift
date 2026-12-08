import Compression
import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// 警情效果包：文本 → effects（从 Veyra 的 police-metadata.sqlite 预生成）
/// 表结构：effects(id, z=zlib(JSON)) / map(h=FNV1a64(规范化台词), eid)
final class HUDStore {
    private var db: OpaquePointer?
    private var cache: [UInt64: PoliceEffects?] = [:]

    init?(path: String) {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let h = handle else {
            if let h = handle { sqlite3_close(h) }
            return nil
        }
        db = h
        sqlite3_busy_timeout(h, 300)
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    /// 与生成端一致的规范化：小写、只留字母数字与中文、压缩空白
    static func normalize(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in text.lowercased().unicodeScalars {
            let isAlnum = (scalar.value >= 97 && scalar.value <= 122) ||      // a-z
                          (scalar.value >= 48 && scalar.value <= 57) ||      // 0-9
                          (scalar.value >= 0x4E00 && scalar.value <= 0x9FFF) // CJK
            if isAlnum {
                if pendingSpace && !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.append(scalar)
            } else {
                pendingSpace = true
            }
        }
        return String(out)
    }

    static func fnv1a64(_ text: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            h ^= UInt64(byte)
            h = h &* 0x100000001b3
        }
        return h
    }

    func effects(for text: String) -> PoliceEffects? {
        let key = Self.fnv1a64(Self.normalize(text))
        if let cached = cache[key] { return cached }
        let result = load(key: key)
        if cache.count > 512 { cache.removeAll() }
        cache[key] = result
        return result
    }

    private func load(key: UInt64) -> PoliceEffects? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        let sql = "select e.z from map m join effects e on e.id = m.eid where m.h = ? limit 1"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return nil }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_int64(s, 1, Int64(bitPattern: key))
        guard sqlite3_step(s) == SQLITE_ROW,
              let blob = sqlite3_column_blob(s, 0) else { return nil }
        let length = Int(sqlite3_column_bytes(s, 0))
        let data = Data(bytes: blob, count: length)
        return PoliceEffects(zlib: data)
    }
}

/// 解压后的 effects JSON
struct PoliceEffects {
    let items: [[String: Any]]

    init?(zlib data: Data) {
        guard let raw = Self.inflate(data),
              let object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let effects = object["e"] as? [[String: Any]] else { return nil }
        items = effects
    }

    private static func inflate(_ data: Data) -> Data? {
        // Python zlib.compress 产生 zlib 包装（2 字节头 + adler32 尾），
        // Apple 的 COMPRESSION_ZLIB 是裸 deflate，所以跳过前两字节。
        guard data.count > 6 else { return nil }
        let raw = data.subdata(in: 2..<data.count)
        guard !raw.isEmpty else { return nil }

        var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
                                        dst_size: 0,
                                        src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
                                        src_size: 0,
                                        state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            return nil
        }
        defer { compression_stream_destroy(&stream) }

        let outCapacity = max(4096, raw.count * 8)
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: outCapacity)
        let status = raw.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> compression_status in
            stream.src_ptr = src.bindMemory(to: UInt8.self).baseAddress!
            stream.src_size = raw.count
            var result = COMPRESSION_STATUS_OK
            repeat {
                buffer.withUnsafeMutableBufferPointer { dst in
                    stream.dst_ptr = dst.baseAddress!
                    stream.dst_size = dst.count
                    result = compression_stream_process(&stream, 1)
                    let produced = dst.count - stream.dst_size
                    if produced > 0 { out.append(contentsOf: dst[0..<produced]) }
                }
            } while result == COMPRESSION_STATUS_OK && out.count < 1 << 20
            return result
        }
        guard status != COMPRESSION_STATUS_ERROR, !out.isEmpty else { return nil }
        return out
    }
}
