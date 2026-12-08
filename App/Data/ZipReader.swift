import Compression
import Foundation

struct ZipEntry {
    let name: String
    let method: UInt16
    let compressedSize: UInt64
    let uncompressedSize: UInt64
    let localHeaderOffset: UInt64

    var fileName: String { (name as NSString).lastPathComponent }
}

enum ZipError: LocalizedError {
    case notZip
    case zip64Unsupported
    case encrypted(String)
    case unsupportedMethod(UInt16, String)
    case corrupt(String)
    case sizeMismatch(String, Int, Int)

    var errorDescription: String? {
        switch self {
        case .notZip: return "这不是一个有效的 ZIP 文件"
        case .zip64Unsupported: return "暂不支持 ZIP64 格式的压缩包"
        case .encrypted(let name): return "压缩包条目被加密：\(name)"
        case .unsupportedMethod(let m, let name): return "不支持的压缩方式 \(m)：\(name)"
        case .corrupt(let name): return "压缩包损坏：\(name)"
        case .sizeMismatch(let name, let expected, let actual):
            return "\(name) 解压后大小不符（应为 \(expected)，实际 \(actual)）"
        }
    }
}

/// 极简 ZIP 读取器：只做「列条目 + 解出单个条目」两件事。
/// 上游的 police_pack.zip 是 ZIP_STORED（无压缩），走直接拷贝；如果是 deflate 则用 Compression 流式解压。
/// 全程按 1 MB 分块，2 GB 的包也不会把内存打爆。
final class ZipReader {
    let url: URL
    private let handle: FileHandle
    private let fileSize: UInt64
    private(set) var entries: [ZipEntry] = []

    init(url: URL) throws {
        self.url = url
        self.handle = try FileHandle(forReadingFrom: url)
        self.fileSize = try handle.seekToEnd()
        try readCentralDirectory()
    }

    deinit {
        try? handle.close()
    }

    // MARK: - 中央目录

    private func readCentralDirectory() throws {
        let tailLength = min(fileSize, 70_000)
        guard tailLength >= 22 else { throw ZipError.notZip }

        try handle.seek(toOffset: fileSize - tailLength)
        guard let tail = try handle.read(upToCount: Int(tailLength)) else { throw ZipError.notZip }

        var eocd = -1
        var index = tail.count - 22
        while index >= 0 {
            if tail[index] == 0x50, tail[index + 1] == 0x4B,
               tail[index + 2] == 0x05, tail[index + 3] == 0x06 {
                eocd = index
                break
            }
            index -= 1
        }
        guard eocd >= 0 else { throw ZipError.notZip }

        let totalEntries = Int(Self.le16(tail, eocd + 10))
        let cdSize = UInt64(Self.le32(tail, eocd + 12))
        let cdOffset = UInt64(Self.le32(tail, eocd + 16))

        guard cdOffset != 0xFFFF_FFFF, totalEntries != 0xFFFF else { throw ZipError.zip64Unsupported }
        guard cdSize > 0, cdOffset + cdSize <= fileSize else { throw ZipError.corrupt("central directory") }

        try handle.seek(toOffset: cdOffset)
        guard let cd = try handle.read(upToCount: Int(cdSize)) else { throw ZipError.corrupt("central directory") }

        var offset = 0
        while offset + 46 <= cd.count {
            guard Self.le32(cd, offset) == 0x0201_4B50 else { break }
            let flags = Self.le16(cd, offset + 8)
            let method = Self.le16(cd, offset + 10)
            let compressed = UInt64(Self.le32(cd, offset + 20))
            let uncompressed = UInt64(Self.le32(cd, offset + 24))
            let nameLength = Int(Self.le16(cd, offset + 28))
            let extraLength = Int(Self.le16(cd, offset + 30))
            let commentLength = Int(Self.le16(cd, offset + 32))
            let localOffset = UInt64(Self.le32(cd, offset + 42))

            let nameStart = offset + 46
            guard nameStart + nameLength <= cd.count else { break }
            let nameData = cd.subdata(in: nameStart..<(nameStart + nameLength))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)

            if flags & 0x0001 != 0 { throw ZipError.encrypted(name) }
            entries.append(ZipEntry(name: name,
                                    method: method,
                                    compressedSize: compressed,
                                    uncompressedSize: uncompressed,
                                    localHeaderOffset: localOffset))

            offset = nameStart + nameLength + extraLength + commentLength
        }
    }

    // MARK: - 解出单个条目

    func extract(_ entry: ZipEntry, to destination: URL) throws {
        try handle.seek(toOffset: entry.localHeaderOffset)
        guard let header = try handle.read(upToCount: 30),
              header.count == 30,
              Self.le32(header, 0) == 0x0403_4B50 else {
            throw ZipError.corrupt(entry.name)
        }
        let nameLength = Int(Self.le16(header, 26))
        let extraLength = Int(Self.le16(header, 28))
        let dataOffset = entry.localHeaderOffset + 30
            + UInt64(nameLength) + UInt64(extraLength)

        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        try handle.seek(toOffset: dataOffset)
        let written: Int
        switch entry.method {
        case 0:
            written = try copyStored(entry, to: output)
        case 8:
            written = try inflate(entry, to: output)
        default:
            throw ZipError.unsupportedMethod(entry.method, entry.name)
        }

        // 中央目录里写了原始大小，解出来对不上就是数据坏了 —— 宁可报错也不留半截文件
        if entry.uncompressedSize > 0, UInt64(written) != entry.uncompressedSize {
            throw ZipError.sizeMismatch(entry.name, Int(entry.uncompressedSize), written)
        }
    }

    private func copyStored(_ entry: ZipEntry, to output: FileHandle) throws -> Int {
        let chunkSize = 4 << 20
        var remaining = entry.compressedSize
        var written = 0
        while remaining > 0 {
            let want = Int(min(UInt64(chunkSize), remaining))
            guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else {
                throw ZipError.corrupt(entry.name)
            }
            remaining -= UInt64(chunk.count)
            try output.write(contentsOf: chunk)
            written += chunk.count
        }
        return written
    }

    private func inflate(_ entry: ZipEntry, to output: FileHandle) throws -> Int {
        var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 0x1)!,
                                        dst_size: 0,
                                        src_ptr: UnsafePointer<UInt8>(bitPattern: 0x1)!,
                                        src_size: 0,
                                        state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZipError.corrupt(entry.name)
        }
        defer { compression_stream_destroy(&stream) }

        let outCapacity = 1 << 20
        let outBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: outCapacity)
        defer { outBuffer.deallocate() }
        let inCapacity = 1 << 20
        let inBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: inCapacity)
        defer { inBuffer.deallocate() }

        // COMPRESSION_STREAM_FINALIZE == 1（C 枚举常量）
        let finalizeFlag: Int32 = 1
        var remaining = entry.compressedSize
        var ended = false
        var written = 0

        while remaining > 0 && !ended {
            let want = Int(min(UInt64(inCapacity), remaining))
            guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else {
                throw ZipError.corrupt(entry.name)
            }
            remaining -= UInt64(chunk.count)
            _ = chunk.copyBytes(to: inBuffer, count: chunk.count)
            stream.src_ptr = UnsafePointer(inBuffer)
            stream.src_size = chunk.count
            let isLast = remaining == 0

            repeat {
                stream.dst_ptr = outBuffer
                stream.dst_size = outCapacity
                let status = compression_stream_process(&stream, isLast ? finalizeFlag : 0)
                if status == COMPRESSION_STATUS_ERROR { throw ZipError.corrupt(entry.name) }
                if status == COMPRESSION_STATUS_END { ended = true }
                let produced = outCapacity - stream.dst_size
                if produced > 0 {
                    try output.write(contentsOf: Data(bytes: outBuffer, count: produced))
                    written += produced
                }
            } while !ended && stream.src_size > 0
        }

        // 关键修复：最后一块之后压缩流内部可能还压着输出，必须继续 flush 到 END
        if !ended {
            stream.src_ptr = UnsafePointer(inBuffer)
            stream.src_size = 0
            while !ended {
                stream.dst_ptr = outBuffer
                stream.dst_size = outCapacity
                let status = compression_stream_process(&stream, finalizeFlag)
                if status == COMPRESSION_STATUS_ERROR { throw ZipError.corrupt(entry.name) }
                if status == COMPRESSION_STATUS_END { ended = true }
                let produced = outCapacity - stream.dst_size
                if produced > 0 {
                    try output.write(contentsOf: Data(bytes: outBuffer, count: produced))
                    written += produced
                }
                if produced == 0 && status == COMPRESSION_STATUS_OK { break }
            }
        }

        return written
    }

    // MARK: - 小端读取

    private static func le16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func le32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
