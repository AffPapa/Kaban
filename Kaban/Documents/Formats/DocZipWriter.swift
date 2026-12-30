import Compression
import Foundation

/// Запись архива zip для .xlsx и .docx: сжимает системный Compression («сырой» DEFLATE), оглавление пишем сами.
/// Время записей всегда одно и то же (1.01.1980): одинаковая таблица даёт одинаковый файл и не выдаёт, когда её сохранили.
struct DocZipWriter {
    private var out = Data()
    private var directory = Data()
    private var count = 0

    mutating func add(_ name: String, _ body: Data) throws {
        let packed = Self.deflate(body)
        let method = packed == nil ? 0 : 8
        let bytes = packed ?? body
        let offset = out.count
        guard body.count < 0xFFFF_FFFF, offset + bytes.count < 0xFFFF_0000, count < 0xFFFE else { throw DocFileError.tooBig }
        let title = Data(name.utf8)
        // Общая часть заголовка записи и строки оглавления: версия, признак имён в UTF-8, способ, время, дата, сумма, размеры.
        var common = Data()
        Self.put16(&common, 20); Self.put16(&common, 0x0800); Self.put16(&common, method)
        Self.put16(&common, 0); Self.put16(&common, 0x0021)
        Self.put32(&common, Int(XlsxZip.crc(body))); Self.put32(&common, bytes.count); Self.put32(&common, body.count)
        Self.put16(&common, title.count); Self.put16(&common, 0)

        out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04]); out.append(common); out.append(title); out.append(bytes)

        directory.append(contentsOf: [0x50, 0x4B, 0x01, 0x02]); Self.put16(&directory, 20); directory.append(common)
        Self.put16(&directory, 0); Self.put16(&directory, 0); Self.put16(&directory, 0)
        Self.put32(&directory, 0); Self.put32(&directory, offset); directory.append(title)
        count += 1
    }

    func finish() -> Data {
        var d = out
        d.append(directory)
        d.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        Self.put16(&d, 0); Self.put16(&d, 0); Self.put16(&d, count); Self.put16(&d, count)
        Self.put32(&d, directory.count); Self.put32(&d, out.count); Self.put16(&d, 0)
        return d
    }

    private static func put16(_ d: inout Data, _ v: Int) { d.append(UInt8(v & 0xFF)); d.append(UInt8(v >> 8 & 0xFF)) }
    private static func put32(_ d: inout Data, _ v: Int) { put16(&d, v & 0xFFFF); put16(&d, v >> 16 & 0xFFFF) }

    /// nil — сжатие не уменьшило: запись кладётся как есть.
    private static func deflate(_ body: Data) -> Data? {
        guard body.count > 64 else { return nil }
        var packed = Data(count: body.count)
        let n = packed.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            body.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress, let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(d, body.count, s, body.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n > 0, n < body.count else { return nil }
        packed.count = n
        return packed
    }
}
