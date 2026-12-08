import Foundation
import Darwin

/// Decompresses raw LZMA-alone streams (used by Vial's embedded `vial.json` definition)
/// using macOS's built-in `/usr/lib/liblzma.5.dylib` via `dlopen`.
public enum LZMADecoder {

    public enum Error: Swift.Error, LocalizedError {
        case libraryUnavailable
        case initFailed(UInt32)
        case decodeFailed(UInt32)

        public var errorDescription: String? {
            switch self {
            case .libraryUnavailable: return "macOS liblzma.5.dylib unavailable"
            case .initFailed(let code): return "lzma_alone_decoder init failed (code \(code))"
            case .decodeFailed(let code): return "lzma_code failed (code \(code))"
            }
        }
    }

    // Matches `lzma_stream` ABI in liblzma (xz-utils 5.x, 64-bit macOS)
    private struct LZMAStream {
        var next_in: UnsafePointer<UInt8>? = nil
        var avail_in: Int = 0
        var total_in: UInt64 = 0

        var next_out: UnsafeMutablePointer<UInt8>? = nil
        var avail_out: Int = 0
        var total_out: UInt64 = 0

        var allocator: UnsafeRawPointer? = nil
        var `internal`: UnsafeMutableRawPointer? = nil

        var reserved_ptr1: UnsafeMutableRawPointer? = nil
        var reserved_ptr2: UnsafeMutableRawPointer? = nil
        var reserved_ptr3: UnsafeMutableRawPointer? = nil
        var reserved_ptr4: UnsafeMutableRawPointer? = nil

        var seek_pos: UInt64 = 0
        var reserved_int2: UInt64 = 0
        var reserved_int3: Int = 0
        var reserved_int4: Int = 0
        var reserved_enum1: UInt32 = 0
        var reserved_enum2: UInt32 = 0
    }

    private typealias AloneDecoderFn = @convention(c) (UnsafeMutableRawPointer, UInt64) -> UInt32
    private typealias CodeFn = @convention(c) (UnsafeMutableRawPointer, UInt32) -> UInt32
    private typealias EndFn = @convention(c) (UnsafeMutableRawPointer) -> Void

    private static let LZMA_OK: UInt32 = 0
    private static let LZMA_STREAM_END: UInt32 = 1
    private static let LZMA_FINISH: UInt32 = 3

    /// Decompresses a raw `.lzma` (`FORMAT_ALONE`) payload into raw bytes.
    public static func decompressAlone(_ input: Data) throws -> Data {
        guard let handle = dlopen("/usr/lib/liblzma.5.dylib", RTLD_LAZY),
              let symInit = dlsym(handle, "lzma_alone_decoder"),
              let symCode = dlsym(handle, "lzma_code"),
              let symEnd = dlsym(handle, "lzma_end") else {
            throw Error.libraryUnavailable
        }

        let aloneDecoder = unsafeBitCast(symInit, to: AloneDecoderFn.self)
        let lzmaCode = unsafeBitCast(symCode, to: CodeFn.self)
        let lzmaEnd = unsafeBitCast(symEnd, to: EndFn.self)

        let streamPtr = UnsafeMutablePointer<LZMAStream>.allocate(capacity: 1)
        streamPtr.initialize(to: LZMAStream())
        defer {
            streamPtr.deinitialize(count: 1)
            streamPtr.deallocate()
        }

        let rawStreamPtr = UnsafeMutableRawPointer(streamPtr)
        let retInit = aloneDecoder(rawStreamPtr, UInt64.max)
        guard retInit == LZMA_OK else {
            throw Error.initFailed(retInit)
        }
        defer { lzmaEnd(rawStreamPtr) }

        var output = Data()
        let chunkSize = 16 * 1024
        var outBuf = [UInt8](repeating: 0, count: chunkSize)

        try input.withUnsafeBytes { rawIn in
            guard let baseIn = rawIn.bindMemory(to: UInt8.self).baseAddress else { return }
            streamPtr.pointee.next_in = baseIn
            streamPtr.pointee.avail_in = input.count

            while true {
                let status: UInt32 = outBuf.withUnsafeMutableBufferPointer { buf in
                    streamPtr.pointee.next_out = buf.baseAddress
                    streamPtr.pointee.avail_out = chunkSize
                    let ret = lzmaCode(rawStreamPtr, LZMA_FINISH)
                    let produced = chunkSize - streamPtr.pointee.avail_out
                    if produced > 0 {
                        output.append(buf.baseAddress!, count: produced)
                    }
                    return ret
                }

                if status == LZMA_STREAM_END {
                    break
                } else if status == LZMA_OK {
                    // Safety cap at 4MB to prevent zip bombs
                    if output.count > 4 * 1024 * 1024 {
                        throw Error.decodeFailed(99)
                    }
                    continue
                } else {
                    throw Error.decodeFailed(status)
                }
            }
        }

        return output
    }
}
