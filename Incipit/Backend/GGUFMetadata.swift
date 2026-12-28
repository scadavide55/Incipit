import Foundation

/// The parts of a GGUF header the app needs, read without loading the weights.
struct GGUFMetadata: Sendable {
    let architecture: String
    let name: String?
    let contextLength: Int?
    let parameterCount: Int

    static func read(from url: URL) throws -> GGUFMetadata {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .alwaysMapped)
        } catch {
            throw BackendError("The file “\(url.lastPathComponent)” could not be opened.")
        }
        var reader = Reader(data: data)
        let damaged = BackendError("“\(url.lastPathComponent)” is not a complete GGUF model file.")
        do {
            guard try reader.bytes(4) == Array("GGUF".utf8) else { throw damaged }
            let version: UInt32 = try reader.integer()
            guard version >= 2 else {
                throw BackendError("“\(url.lastPathComponent)” uses an old GGUF version that is no longer supported.")
            }
            let tensorCount: UInt64 = try reader.integer()
            let keyCount: UInt64 = try reader.integer()

            var strings: [String: String] = [:]
            var numbers: [String: Int] = [:]
            for _ in 0..<keyCount {
                let key = try reader.string()
                let type: UInt32 = try reader.integer()
                switch type {
                case 8: strings[key] = try reader.string()
                case 4: numbers[key] = Int(try reader.integer() as UInt32)
                case 5: numbers[key] = Int(try reader.integer() as Int32)
                case 10: numbers[key] = Int(clamping: try reader.integer() as UInt64)
                case 11: numbers[key] = Int(try reader.integer() as Int64)
                default: try reader.skipValue(type: type)
                }
            }

            var parameters = 0
            for _ in 0..<tensorCount {
                _ = try reader.string()
                let dimensions: UInt32 = try reader.integer()
                var size = 1
                for _ in 0..<dimensions { size *= Int(clamping: try reader.integer() as UInt64) }
                _ = try reader.integer() as UInt32
                _ = try reader.integer() as UInt64
                parameters += size
            }

            guard let architecture = strings["general.architecture"] else { throw damaged }
            return GGUFMetadata(
                architecture: architecture,
                name: strings["general.name"],
                contextLength: numbers["\(architecture).context_length"],
                parameterCount: parameters
            )
        } catch is Reader.OutOfBounds {
            throw damaged
        }
    }

    private struct Reader {
        struct OutOfBounds: Error {}
        let data: Data
        var offset = 0

        mutating func advance(_ count: Int) throws -> Int {
            guard count >= 0, offset <= data.count - count else { throw OutOfBounds() }
            defer { offset += count }
            return data.startIndex + offset
        }

        mutating func bytes(_ count: Int) throws -> [UInt8] {
            let start = try advance(count)
            return Array(data[start..<start + count])
        }

        mutating func integer<T: FixedWidthInteger>() throws -> T {
            let start = try advance(MemoryLayout<T>.size)
            var value: T = 0
            for index in 0..<MemoryLayout<T>.size {
                value |= T(truncatingIfNeeded: data[start + index]) << (8 * index)
            }
            return value
        }

        mutating func string() throws -> String {
            let length = Int(clamping: try integer() as UInt64)
            return String(decoding: try bytes(length), as: UTF8.self)
        }

        mutating func skipValue(type: UInt32) throws {
            switch type {
            case 0, 1, 7: _ = try advance(1)
            case 2, 3: _ = try advance(2)
            case 4, 5, 6: _ = try advance(4)
            case 10, 11, 12: _ = try advance(8)
            case 8: _ = try advance(Int(clamping: try integer() as UInt64))
            case 9:
                let elementType: UInt32 = try integer()
                let count: UInt64 = try integer()
                for _ in 0..<count { try skipValue(type: elementType) }
            default: throw OutOfBounds()
            }
        }
    }
}
