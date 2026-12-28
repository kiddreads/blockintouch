import Foundation

/// Just enough Mach-O to tell whether an arm64 executable is FairPlay-encrypted.
enum MachO {
    private static let arm64: UInt32 = 0x0100_000C

    /// `read(offset, length)` returns those bytes of the executable.
    static func isEncrypted(read: (Int, Int) throws -> Data) throws -> Bool {
        let invalid = BlockintouchError.message("That app's program isn't an arm64 iOS binary.")
        var slice = 0
        var header = try [UInt8](read(0, 32))
        guard header.count == 32 else { throw invalid }

        let fatMagic = big(header, 0)
        if fatMagic == 0xCAFE_BABE || fatMagic == 0xCAFE_BABF {
            let wide = fatMagic == 0xCAFE_BABF
            let count = Int(big(header, 4))
            let stride = wide ? 32 : 20
            guard (1...20).contains(count) else { throw invalid }
            let table = try [UInt8](read(8, count * stride))
            guard table.count == count * stride,
                  let index = (0..<count).first(where: { big(table, $0 * stride) == arm64 })
            else { throw invalid }
            let entry = index * stride
            let offset = wide
                ? UInt64(big(table, entry + 8)) << 32 | UInt64(big(table, entry + 12))
                : UInt64(big(table, entry + 8))
            guard offset < 1 << 31 else { throw invalid }
            slice = Int(offset)
            header = try [UInt8](read(slice, 32))
            guard header.count == 32 else { throw invalid }
        }

        guard little(header, 0) == 0xFEED_FACF, little(header, 4) == arm64 else { throw invalid }
        let commandCount = Int(little(header, 16))
        let commandBytes = Int(little(header, 20))
        guard commandBytes > 0, commandBytes <= 4 << 20 else { throw invalid }
        let commands = try [UInt8](read(slice + 32, commandBytes))
        guard commands.count == commandBytes else { throw invalid }

        var offset = 0
        for _ in 0..<commandCount {
            guard offset + 8 <= commands.count else { throw invalid }
            let command = little(commands, offset)
            let size = Int(little(commands, offset + 4))
            guard size >= 8, offset + size <= commands.count else { throw invalid }
            // LC_ENCRYPTION_INFO_64 / LC_ENCRYPTION_INFO: cryptid is the fifth word.
            if (command == 0x2C || command == 0x21), size >= 20, little(commands, offset + 16) != 0 {
                return true
            }
            offset += size
        }
        return false
    }

    private static func little(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
    }

    private static func big(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        little(bytes, at).byteSwapped
    }
}
