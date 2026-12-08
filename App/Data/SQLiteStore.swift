import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct TrackInfo {
    var n: Int = 0
    var title: String = ""
    var duration: Double = 0
    var stationZh: String = ""
    var stationEn: String = ""
}

struct Cue: Identifiable, Equatable {
    let id: Int
    let start: Double
    let end: Double
    let src: String
    let zh: String
    let speaker: String
}

/// 只读封装 Android 版的两种 schema：
/// - 标准库（radio/music/npc）：tracks(n,id,title,duration,station_zh,station_en,category) + cue(n,a,b,src,zh,speaker)
/// - 警用去重库（police）：tracks(n,duration,canon_id) + cue(canon_id,a,b,src,zh,speaker)
final class SQLiteStore {
    private var db: OpaquePointer?
    private let dbURL: URL
    private let hasCanonSchema: Bool

    private var cachedTrackN = -1
    private var cachedInfo: TrackInfo?
    private var cachedCues: [Cue] = []

    init?(path: String) {
        dbURL = URL(fileURLWithPath: path)
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let h = handle else {
            if let h = handle { sqlite3_close(h) }
            return nil
        }
        db = h
        sqlite3_busy_timeout(h, 500)
        hasCanonSchema = SQLiteStore.columnExists(h, table: "tracks", column: "canon_id")
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    /// bundle 里的库可能是 WAL 模式，只读打开会失败；用它判断是否真的可用。
    func isUsable() -> Bool {
        let ok = withStatement("SELECT count(*) FROM tracks") { stmt in
            sqlite3_step(stmt) == SQLITE_ROW
        }
        return ok ?? false
    }

    // MARK: - 时长表（供 C++ 的 tracker 判断音轨长度 / coast 时间）

    /// cacheURL 非空时会把时长表写成 durations.cache.bin（警用库 112 万轨，没缓存要扫 1~2 秒）
    func loadAllTrackDurations(cacheURL: URL? = nil) -> [Double]? {
        let size = dbSize
        if let cacheURL, let cached = readDurationCache(cacheURL, expectedDbSize: size) {
            return cached
        }

        guard let maxN = withStatement("SELECT COALESCE(MAX(n),0) FROM tracks", { stmt -> Int in
            sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
        }), maxN > 0, maxN < 4_000_000 else {
            return nil
        }

        var durations = [Double](repeating: 0, count: maxN + 1)
        _ = withStatement("SELECT n, duration FROM tracks") { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW {
                let n = Int(sqlite3_column_int64(stmt, 0))
                if n >= 1 && n <= maxN {
                    durations[n] = sqlite3_column_double(stmt, 1)
                }
            }
        }

        if let cacheURL, maxN > 5_000 {
            writeDurationCache(cacheURL, durations: durations)
        }
        return durations
    }

    // MARK: - 时长缓存（自定义小端格式：GSCI magic + dbSize + count + LE doubles）

    private var dbSize: Int64 {
        guard let values = try? dbURL.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else { return 0 }
        return Int64(size)
    }

    private func readDurationCache(_ url: URL, expectedDbSize: Int64) -> [Double]? {
        guard expectedDbSize > 0,
              let data = try? Data(contentsOf: url),
              data.count >= 16 else { return nil }
        guard SQLiteStore.le32(data, 0) == 0x4753_4349 else { return nil }
        guard SQLiteStore.le64(data, 4) == UInt64(expectedDbSize) else { return nil }
        let count = Int(SQLiteStore.le32(data, 12))
        guard count > 0, count <= 4_000_000, data.count >= 16 + count * 8 else { return nil }
        var out = [Double](repeating: 0, count: count)
        for index in 0..<count {
            out[index] = Double(bitPattern: SQLiteStore.le64(data, 16 + index * 8))
        }
        return out
    }

    private func writeDurationCache(_ url: URL, durations: [Double]) {
        var data = Data(capacity: 16 + durations.count * 8)
        SQLiteStore.append32(&data, 0x4753_4349)
        SQLiteStore.append64(&data, UInt64(max(dbSize, 0)))
        SQLiteStore.append32(&data, UInt32(durations.count))
        for value in durations {
            SQLiteStore.append64(&data, value.bitPattern)
        }
        try? data.write(to: url, options: .atomic)
    }

    private static func le16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func le32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func le64(_ data: Data, _ offset: Int) -> UInt64 {
        UInt64(le32(data, offset)) | (UInt64(le32(data, offset + 4)) << 32)
    }

    private static func append32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func append64(_ data: inout Data, _ value: UInt64) {
        append32(&data, UInt32(value & 0xFFFF_FFFF))
        append32(&data, UInt32((value >> 32) & 0xFFFF_FFFF))
    }

    // MARK: - 查询

    func track(n: Int) -> TrackInfo? {
        guard n > 0 else { return nil }
        if n == cachedTrackN, let cachedInfo { return cachedInfo }
        load(n: n)
        return cachedInfo
    }

    func cues(n: Int) -> [Cue] {
        guard n > 0 else { return [] }
        if n != cachedTrackN { load(n: n) }
        return cachedCues
    }

    private func load(n: Int) {
        var info: TrackInfo?
        var list: [Cue] = []

        if hasCanonSchema {
            var canonId = -1
            var duration = 0.0
            _ = withStatement("SELECT duration, canon_id FROM tracks WHERE n=?") { stmt in
                sqlite3_bind_int64(stmt, 1, Int64(n))
                if sqlite3_step(stmt) == SQLITE_ROW {
                    duration = sqlite3_column_double(stmt, 0)
                    canonId = Int(sqlite3_column_int64(stmt, 1))
                }
            }
            if canonId > 0 {
                info = TrackInfo(n: n, title: "警用电台", duration: duration,
                                 stationZh: "警用电台", stationEn: "Police Dispatch")
                list = queryCues(sql: "SELECT a, b, src, zh, speaker FROM cue WHERE canon_id=? ORDER BY a",
                                 bind: canonId)
            }
        } else {
            var track: TrackInfo?
            var duration = 0.0
            _ = withStatement("SELECT n, id, title, duration, station_zh, station_en FROM tracks WHERE n=?") { stmt in
                sqlite3_bind_int64(stmt, 1, Int64(n))
                if sqlite3_step(stmt) == SQLITE_ROW {
                    track = TrackInfo(
                        n: n,
                        title: SQLiteStore.text(stmt, 2),
                        duration: sqlite3_column_double(stmt, 3),
                        stationZh: SQLiteStore.text(stmt, 4),
                        stationEn: SQLiteStore.text(stmt, 5)
                    )
                    duration = sqlite3_column_double(stmt, 3)
                }
            }
            if var track {
                track.duration = duration
                info = track
            }
            list = queryCues(sql: "SELECT a, b, src, zh, speaker FROM cue WHERE n=? ORDER BY a", bind: n)
        }

        cachedTrackN = n
        cachedInfo = info
        cachedCues = list
    }

    private func queryCues(sql: String, bind: Int) -> [Cue] {
        var out: [Cue] = []
        _ = withStatement(sql) { stmt in
            sqlite3_bind_int64(stmt, 1, Int64(bind))
            var index = 0
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(Cue(id: index,
                               start: sqlite3_column_double(stmt, 0),
                               end: sqlite3_column_double(stmt, 1),
                               src: SQLiteStore.text(stmt, 2),
                               zh: SQLiteStore.text(stmt, 3),
                               speaker: SQLiteStore.text(stmt, 4)))
                index += 1
            }
        }
        return out
    }

    // MARK: - 工具

    private func withStatement<T>(_ sql: String, _ body: (OpaquePointer) -> T) -> T? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return nil }
        defer { sqlite3_finalize(s) }
        return body(s)
    }

    private static func columnExists(_ db: OpaquePointer, table: String, column: String) -> Bool {
        var stmt: OpaquePointer?
        let sql = "SELECT 1 FROM pragma_table_info('\(table)') WHERE name=? LIMIT 1"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return false }
        defer { sqlite3_finalize(s) }
        sqlite3_bind_text(s, 1, column, -1, SQLITE_TRANSIENT)
        return sqlite3_step(s) == SQLITE_ROW
    }

    private static func text(_ stmt: OpaquePointer, _ column: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, column) else { return "" }
        return String(cString: ptr)
    }
}
