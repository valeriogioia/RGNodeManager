import CryptoKit
import Foundation

/// Signed status and image information from the selected LXMF peer.
struct FirmwareInfo: Decodable, Sendable {
    let board: String
    let imageSize: Int
    let imageHash: String
    let sequence: UInt32
    let state: Int
    let directTCP: Bool

    var boardName: String {
        switch board {
        case "heltec_v4": return "Heltec V4"
        case "heltec_v4_r8": return "Heltec V4 R8"
        default: return board
        }
    }

    /// Keep a previous trial or restart from being mistaken for an available update.
    func checkState() throws {
        switch state {
        case 0...5, 8:
            guard !imageHash.isEmpty else {
                throw EngineFailure.rejected("The board is preparing firmware. Check again in a minute.")
            }
        case 6, 7:
            throw EngineFailure.rejected("The board is restarting or running a firmware trial. Wait for confirmation or rollback before checking again.")
        case 9, 10:
            throw EngineFailure.rejected("Finish the pending settings change before updating firmware.")
        default:
            throw EngineFailure.invalid
        }
    }
}

/// Measurements of a patch built by the helper from two previously verified public images.
struct FirmwarePatch: Decodable, Sendable {
    let payloadSize: Int
    let patchSize: Int
    let blocks: Data
}

/// Keep the node, base, destination and sequence together for one explicit install action.
struct FirmwarePlan: Sendable {
    let node: String
    let info: FirmwareInfo
    let current: FirmwareAsset
    let latest: FirmwareAsset

    var available: Bool { current != latest }
    var canInstall: Bool {
        available && info.directTCP && info.sequence < UInt32.max && (try? info.checkState()) != nil
    }

    /// Construct a canonical MessagePack map locally. The helper cannot ask to sign arbitrary data.
    func signingBytes(_ patch: FirmwarePatch) throws -> Data {
        guard canInstall, current.board == info.board, latest.board == info.board,
              current.size == info.imageSize, current.digest.hasPrefix(info.imageHash),
              (1...2_088_960).contains(patch.payloadSize), (1...8_388_608).contains(patch.patchSize),
              patch.blocks.count == (patch.payloadSize + 4095) / 4096 * 16
        else { throw EngineFailure.invalid }
        var body = Data([0x8d])
        for (number, value) in [
            FieldValue.uint(1), .uint(Int(info.sequence) + 1), .text(info.board), .text(latest.tag),
            .uint(latest.size), .bytes(try Self.digest(latest.digest)), .uint(current.size),
            .bytes(try Self.digest(current.digest)), .uint(1), .uint(patch.payloadSize),
            .uint(patch.patchSize), .uint(4096), .bytes(patch.blocks),
        ].enumerated() {
            body.append(UInt8(number + 1))
            try value.write(to: &body)
        }
        guard body.count + 80 <= 8185 else { throw EngineFailure.invalid }
        return Data("RGNode firmware manifest 1\0".utf8) + Data(SHA256.hash(data: body))
    }

    /// Parse only complete 32-byte image hashes.
    private static func digest(_ text: String) throws -> Data {
        var hex = text[...]
        var result = Data()
        guard hex.count == 64 else { throw EngineFailure.invalid }
        while !hex.isEmpty {
            guard let byte = UInt8(hex.prefix(2), radix: 16) else { throw EngineFailure.invalid }
            result.append(byte)
            hex = hex.dropFirst(2)
        }
        return result
    }

    /// RGNode manifest format 1 uses only unsigned integers, short strings and binary data.
    private enum FieldValue {
        case uint(Int), text(String), bytes(Data)

        /// Write the shortest legal encoding, in the same order used by the board's bundle tool.
        func write(to body: inout Data) throws {
            switch self {
            case .uint(let n):
                guard let value = UInt32(exactly: n) else { throw EngineFailure.invalid }
                switch n {
                case 0...127: body.append(UInt8(n))
                case 128...255: body.append(contentsOf: [0xcc, UInt8(n)])
                case 256...65535:
                    body.append(0xcd)
                    withUnsafeBytes(of: UInt16(n).bigEndian) { body.append(contentsOf: $0) }
                default:
                    body.append(0xce)
                    withUnsafeBytes(of: value.bigEndian) { body.append(contentsOf: $0) }
                }
            case .text(let s):
                guard s.utf8.count <= 31 else { throw EngineFailure.invalid }
                body.append(0xa0 | UInt8(s.utf8.count))
                body.append(contentsOf: s.utf8)
            case .bytes(let data):
                guard let length = UInt16(exactly: data.count) else { throw EngineFailure.invalid }
                if length < 256 {
                    body.append(contentsOf: [0xc4, UInt8(length)])
                } else {
                    body.append(0xc5)
                    withUnsafeBytes(of: length.bigEndian) { body.append(contentsOf: $0) }
                }
                body.append(data)
            }
        }
    }
}

/// Transient progress for one firmware sheet. No keys, images or credentials live here.
struct FirmwareState {
    enum Phase { case checking, reviewed, installing, complete, failed }
    var phase: Phase = .checking
    var plan: FirmwarePlan?
    var message = "Connecting to Reticulum…"
    var fraction: Double?
    var stopping = false
    var busy: Bool { phase == .checking || phase == .installing }
}
