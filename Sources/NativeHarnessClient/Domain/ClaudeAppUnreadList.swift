import Foundation

struct ClaudeAppUnreadList: Sendable {
    static let key = Data("_https://claude.ai".utf8) + Data([0, 1]) + Data("epitaxy-unread-v1".utf8)
    static let maximumFileBytes = 256 * 1_048_576

    static func defaultFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appending(path: "Library/Application Support/Claude/Local Storage/leveldb", directoryHint: .isDirectory)
    }

    struct Write: Equatable, Sendable {
        let sequence: UInt64
        let value: Data?
    }

    private struct Cached: Sendable {
        let modified: Date?
        let size: Int?
        let write: Write?
    }

    private var files: [String: Cached] = [:]

    mutating func read(folder: URL) -> Set<String>? {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let names = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) else {
            files = [:]
            return nil
        }
        var kept: [String: Cached] = [:]
        var latest: Write?
        for file in names where file.pathExtension == "ldb" || file.pathExtension == "log" {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let size = values.fileSize, size <= Self.maximumFileBytes else { continue }
            let name = file.lastPathComponent
            let cached: Cached
            if let known = files[name], known.modified == values.contentModificationDate, known.size == size {
                cached = known
            } else {
                guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { continue }
                let write = file.pathExtension == "ldb"
                    ? LevelDBFile.tableWrite(of: Self.key, in: data) : LevelDBFile.logWrite(of: Self.key, in: data)
                cached = Cached(modified: values.contentModificationDate, size: size, write: write)
            }
            kept[name] = cached
            if let write = cached.write, write.sequence >= latest?.sequence ?? 0 { latest = write }
        }
        files = kept
        guard let latest else { return nil }
        guard let value = latest.value else { return [] }
        return Self.unreadIDs(in: value)
    }

    static func unreadIDs(in value: Data) -> Set<String>? {
        guard let format = value.first else { return nil }
        let body = value.dropFirst()
        let text: String?
        switch format {
        case 1: text = String(data: body, encoding: .isoLatin1)
        case 0: text = String(data: body, encoding: .utf16LittleEndian)
        default: text = nil
        }
        guard let json = text?.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let state = object["state"] as? [String: Any],
              let ids = state["unreadIds"] as? [Any] else { return nil }
        return Set(ids.compactMap { $0 as? String }.filter { $0.hasPrefix("local_") && $0.count <= 128 })
    }
}

enum LevelDBFile {
    static func tableWrite(of key: Data, in file: Data) -> ClaudeAppUnreadList.Write? {
        let bytes = [UInt8](file)
        guard bytes.count >= 48 else { return nil }
        let footer = Array(bytes[(bytes.count - 48)...])
        guard footer[40...] == [0x57, 0xfb, 0x80, 0x8b, 0x24, 0x75, 0x47, 0xdb][...] else { return nil }
        var position = 0
        guard varint(footer, &position) != nil, varint(footer, &position) != nil,
              let indexOffset = varint(footer, &position), let indexSize = varint(footer, &position),
              let index = block(bytes, offset: indexOffset, size: indexSize) else { return nil }
        let target = [UInt8](key)
        var latest: ClaudeAppUnreadList.Write?
        for (separator, handle) in entries(index) {
            guard separator.count >= 8, !separator.dropLast(8).lexicographicallyPrecedes(target) else { continue }
            var at = 0
            guard let offset = varint(handle, &at), let size = varint(handle, &at),
                  let data = block(bytes, offset: offset, size: size) else { return latest }
            var passed = false
            for (internalKey, value) in entries(data) where internalKey.count >= 8 {
                let user = Array(internalKey.dropLast(8))
                if user == target {
                    let trailer = internalKey.suffix(8).enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
                    let write = ClaudeAppUnreadList.Write(sequence: trailer >> 8,
                                                          value: trailer & 0xff == 1 ? Data(value) : nil)
                    if write.sequence >= latest?.sequence ?? 0 { latest = write }
                } else if target.lexicographicallyPrecedes(user) {
                    passed = true
                    break
                }
            }
            if passed { break }
        }
        return latest
    }

    static func logWrite(of key: Data, in file: Data) -> ClaudeAppUnreadList.Write? {
        let bytes = [UInt8](file)
        let target = [UInt8](key)
        var latest: ClaudeAppUnreadList.Write?
        var batch: [UInt8] = []
        var position = 0
        let blockSize = 32_768
        while position + 7 <= bytes.count {
            let left = blockSize - position % blockSize
            if left < 7 { position += left; continue }
            let length = Int(bytes[position + 4]) | Int(bytes[position + 5]) << 8
            let type = bytes[position + 6]
            let start = position + 7
            guard start + length <= bytes.count, length <= left - 7 else { break }
            let payload = bytes[start..<(start + length)]
            position = start + length
            switch type {
            case 1: batch = Array(payload)
            case 2: batch = Array(payload); continue
            case 3: batch += payload; continue
            case 4: batch += payload
            default: batch = []; continue
            }
            if let write = write(of: target, inBatch: batch), write.sequence >= latest?.sequence ?? 0 { latest = write }
            batch = []
        }
        return latest
    }

    static func write(of target: [UInt8], inBatch batch: [UInt8]) -> ClaudeAppUnreadList.Write? {
        guard batch.count >= 12 else { return nil }
        var sequence = batch[0..<8].enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
        let count = batch[8..<12].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        var position = 12
        var found: ClaudeAppUnreadList.Write?
        for _ in 0..<count {
            guard position < batch.count else { break }
            let tag = batch[position]
            position += 1
            guard let key = slice(batch, &position) else { break }
            var value: [UInt8]?
            if tag == 1 {
                guard let read = slice(batch, &position) else { break }
                value = read
            } else if tag != 0 {
                break
            }
            if key == target { found = .init(sequence: sequence, value: value.map { Data($0) }) }
            sequence += 1
        }
        return found
    }

    private static func block(_ bytes: [UInt8], offset: UInt64, size: UInt64) -> [UInt8]? {
        guard offset < UInt64(bytes.count), size <= UInt64(bytes.count),
              Int(offset) + Int(size) + 1 <= bytes.count else { return nil }
        let raw = Array(bytes[Int(offset)..<(Int(offset) + Int(size))])
        switch bytes[Int(offset) + Int(size)] {
        case 0: return raw
        case 1: return snappy(raw)
        default: return nil
        }
    }

    private static func entries(_ block: [UInt8]) -> [([UInt8], [UInt8])] {
        guard block.count >= 4 else { return [] }
        let restarts = Int(block[block.count - 4]) | Int(block[block.count - 3]) << 8
            | Int(block[block.count - 2]) << 16 | Int(block[block.count - 1]) << 24
        let end = block.count - 4 - 4 * restarts
        guard restarts >= 0, end >= 0 else { return [] }
        var result: [([UInt8], [UInt8])] = []
        var key: [UInt8] = []
        var position = 0
        while position < end {
            guard let shared = varint(block, &position), let unshared = varint(block, &position),
                  let length = varint(block, &position), Int(shared) <= key.count,
                  position + Int(unshared) + Int(length) <= end else { break }
            key = Array(key.prefix(Int(shared))) + block[position..<(position + Int(unshared))]
            position += Int(unshared)
            result.append((key, Array(block[position..<(position + Int(length))])))
            position += Int(length)
        }
        return result
    }

    static func snappy(_ input: [UInt8]) -> [UInt8]? {
        var position = 0
        guard let expected = varint(input, &position), expected <= UInt64(64 * 1_048_576) else { return nil }
        var output: [UInt8] = []
        output.reserveCapacity(Int(expected))
        while position < input.count {
            let tag = input[position]
            position += 1
            switch tag & 3 {
            case 0:
                var length = Int(tag >> 2)
                if length >= 60 {
                    let width = length - 59
                    guard position + width <= input.count else { return nil }
                    length = input[position..<(position + width)].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
                    position += width
                }
                length += 1
                guard position + length <= input.count else { return nil }
                output += input[position..<(position + length)]
                position += length
            default:
                let length: Int
                let distance: Int
                switch tag & 3 {
                case 1:
                    guard position < input.count else { return nil }
                    length = Int((tag >> 2) & 7) + 4
                    distance = Int(tag >> 5) << 8 | Int(input[position])
                    position += 1
                case 2:
                    guard position + 2 <= input.count else { return nil }
                    length = Int(tag >> 2) + 1
                    distance = Int(input[position]) | Int(input[position + 1]) << 8
                    position += 2
                default:
                    guard position + 4 <= input.count else { return nil }
                    length = Int(tag >> 2) + 1
                    distance = input[position..<(position + 4)].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
                    position += 4
                }
                guard distance > 0, distance <= output.count else { return nil }
                let start = output.count - distance
                for offset in 0..<length { output.append(output[start + offset]) }
            }
            guard output.count <= Int(expected) else { return nil }
        }
        return output.count == Int(expected) ? output : nil
    }

    private static func varint(_ bytes: [UInt8], _ position: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while position < bytes.count, shift < 64 {
            let byte = bytes[position]
            position += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte < 0x80 { return result <= UInt64(Int32.max) ? result : nil }
            shift += 7
        }
        return nil
    }

    private static func slice(_ bytes: [UInt8], _ position: inout Int) -> [UInt8]? {
        guard let length = varint(bytes, &position), position + Int(length) <= bytes.count else { return nil }
        defer { position += Int(length) }
        return Array(bytes[position..<(position + Int(length))])
    }
}
