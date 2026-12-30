// Распаковка файла Excel (zip) с пределами размера; тексты ошибок. Таблицу читает `XlsxReader`.
import Compression
import Foundation
import zlib

/// Почему таблицу Excel не удалось прочитать — текстом для человека.
enum XlsxError: Error, Equatable, Sendable {
    /// Старый .xls или файл под паролем (и то и другое — не ZIP, а «составной документ»).
    case legacyOrProtected
    /// Не ZIP или ZIP без книги Excel внутри.
    case notSpreadsheet
    /// ZIP обрезан, оглавление или сжатые данные испорчены, XML не разбирается.
    case damaged
    /// Превышены пределы: размер файла, распакованный размер, число строк или ячеек.
    case tooBig
    /// Сжатие не DEFLATE, многотомный архив и т. п.
    case unsupported

    var text: String {
        switch self {
        case .legacyOrProtected:
            String(localized: "Это старый формат Excel (.xls) или файл под паролем. Откройте его в Excel или Numbers и сохраните как .xlsx без пароля или как CSV.")
        case .notSpreadsheet:
            String(localized: "Это не таблица Excel. Подойдут файлы .xlsx и CSV.")
        case .damaged:
            String(localized: "Файл повреждён: таблицу не удалось прочитать. Выгрузите его заново или сохраните как CSV.")
        case .tooBig:
            String(localized: "Таблица слишком большая: принимаются файлы до 50 МБ, до 20 000 строк и до 500 столбцов, ячейка — до 2 МБ текста. Разделите её на части или уберите лишние столбцы.")
        case .unsupported:
            String(localized: "Такой вид файла .xlsx не поддерживается. Сохраните таблицу заново как .xlsx или как CSV.")
        }
    }
}

/// Пределы разбора — защита от «ZIP-бомб» и от таблиц, которые повесят окно.
struct XlsxLimits: Sendable {
    /// Сам файл на диске.
    var fileBytes = 50 << 20
    /// Одна распакованная запись архива.
    var entryBytes = 64 << 20
    /// Все распакованные записи одного файла вместе.
    var totalBytes = 200 << 20
    /// Записей в оглавлении архива.
    var entries = 10_000
    /// Непустых строк листа (с заголовком).
    var rows = 20_000
    /// Ячеек листа вместе с пропущенными (их приходится дополнять пустыми).
    var cells = 2_000_000
    /// Общих строк книги.
    var sharedStrings = 2_000_000
    /// Столбцов таблицы (и для CSV). Ширина шапки умножается на число строк — без предела две ячейки `A1` и `ZZZ1`
    /// раздували память на гигабайты.
    var columns = 500
    /// Ячеек таблицы CSV после выравнивания строк по ширине шапки. Числа строк у CSV предела нет (его не было и раньше).
    var csvCells = 10_000_000
    /// Байт текста в одной ячейке (и для CSV). Самая большая настоящая ячейка — куки профиля, это сотни килобайт.
    var cellBytes = 2 << 20
    /// Байт текста во всех ячейках таблицы вместе (и для CSV): дальше он целиком идёт в разбор и предпросмотр.
    var textBytes = 64 << 20

    static let standard = XlsxLimits()
}

/// Чтение ZIP: оглавление разбираем сами, записи распаковывает системный Compression («сырой» DEFLATE).
/// Сторонних библиотек и запуска внешних программ нет — работает в песочнице.
final class XlsxZip {
    struct Entry {
        var method: Int
        var packed: Int
        var size: Int
        var crc: UInt32
        var offset: Int
        var encrypted: Bool
    }

    private let data: Data
    private let limits: XlsxLimits
    /// Имя записи строчными буквами → запись (в именах частей книги регистр у разных программ гуляет).
    private(set) var entries: [String: Entry] = [:]
    private var unpacked = 0
    /// Одно имя записано дважды: мы читаем первую запись, система — последнюю, и проверки первой ничего не значат.
    private(set) var repeated = false

    static func isZip(_ data: Data) -> Bool { data.starts(with: [0x50, 0x4B]) }
    /// Составной документ OLE: так выглядят старый .xls и .xlsx, закрытый паролем.
    static func isCompoundDocument(_ data: Data) -> Bool { data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) }

    init(_ raw: Data, limits: XlsxLimits = .standard) throws {
        guard raw.count <= limits.fileBytes else { throw XlsxError.tooBig }
        if Self.isCompoundDocument(raw) { throw XlsxError.legacyOrProtected }
        guard Self.isZip(raw) else { throw XlsxError.notSpreadsheet }
        data = raw.startIndex == 0 ? raw : Data(raw)
        self.limits = limits
        try readDirectory()
    }

    private func u16(_ o: Int) -> Int { Int(data[o]) | Int(data[o + 1]) << 8 }
    private func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
    private func has(_ signature: [UInt8], at o: Int) -> Bool {
        o >= 0 && o + 4 <= data.count && data[o] == signature[0] && data[o + 1] == signature[1]
            && data[o + 2] == signature[2] && data[o + 3] == signature[3]
    }

    /// Конец оглавления ищется с конца файла (после него бывает комментарий), затем читаются записи оглавления.
    /// Размеры берём только отсюда: в заголовке перед данными они у многих программ нулевые.
    private func readDirectory() throws {
        let n = data.count
        guard n >= 22 else { throw XlsxError.damaged }
        var end = -1
        var o = n - 22
        let stop = max(0, n - 22 - 65_535)
        while o >= stop {
            if has([0x50, 0x4B, 0x05, 0x06], at: o) { end = o; break }
            o -= 1
        }
        guard end >= 0 else { throw XlsxError.damaged }
        let count = u16(end + 10), size = u32(end + 12), start = u32(end + 16)
        // Многотомный архив и ZIP64 (больше 4 ГБ или 65 535 записей) — таблице профилей они ни к чему.
        guard u16(end + 4) == 0, u16(end + 6) == 0 else { throw XlsxError.unsupported }
        guard count != 0xFFFF, start != 0xFFFF_FFFF, size != 0xFFFF_FFFF else { throw XlsxError.tooBig }
        guard count <= limits.entries else { throw XlsxError.tooBig }
        guard start + size <= end else { throw XlsxError.damaged }
        var p = start
        var names = Set<String>()
        for _ in 0..<count {
            guard p + 46 <= end, has([0x50, 0x4B, 0x01, 0x02], at: p) else { throw XlsxError.damaged }
            let flags = u16(p + 8), nameLen = u16(p + 28), extraLen = u16(p + 30), commentLen = u16(p + 32)
            guard p + 46 + nameLen + extraLen + commentLen <= end else { throw XlsxError.damaged }
            var name = String(decoding: data[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self).replacingOccurrences(of: "\\", with: "/")
            while name.hasPrefix("/") { name.removeFirst() }
            let e = Entry(method: u16(p + 10), packed: u32(p + 20), size: u32(p + 24), crc: UInt32(truncatingIfNeeded: u32(p + 16)),
                          offset: u32(p + 42), encrypted: flags & 1 != 0)
            if !names.insert(name).inserted { repeated = true }
            if entries[name.lowercased()] == nil { entries[name.lowercased()] = e }
            p += 46 + nameLen + extraLen + commentLen
        }
    }

    func has(_ name: String) -> Bool { entries[name.lowercased()] != nil }

    /// Байты записи по имени; записи нет — nil. Заявленный размер сверяется с пределами ДО распаковки,
    /// а распаковка идёт в буфер ровно этого размера: запись, которая «врёт» о размере, больше него не займёт.
    func read(_ name: String) throws -> Data? {
        guard let e = entries[name.lowercased()] else { return nil }
        if e.encrypted { throw XlsxError.legacyOrProtected }
        guard e.size != 0xFFFF_FFFF, e.packed != 0xFFFF_FFFF, e.size <= limits.entryBytes else { throw XlsxError.tooBig }
        guard unpacked + e.size <= limits.totalBytes else { throw XlsxError.tooBig }
        guard has([0x50, 0x4B, 0x03, 0x04], at: e.offset), e.offset + 30 <= data.count else { throw XlsxError.damaged }
        // Длины имени и доп. поля — из заголовка перед данными: они бывают не такими, как в оглавлении.
        let begin = e.offset + 30 + u16(e.offset + 26) + u16(e.offset + 28)
        guard begin + e.packed <= data.count else { throw XlsxError.damaged }
        unpacked += e.size
        let out: Data
        switch e.method {
        case 0:
            guard e.packed == e.size else { throw XlsxError.damaged }
            out = data.subdata(in: begin..<(begin + e.packed))
        case 8:
            out = try inflate(begin: begin, packed: e.packed, size: e.size)
        default:
            throw XlsxError.unsupported
        }
        guard Self.crc(out) == e.crc else { throw XlsxError.damaged }
        return out
    }

    private func inflate(begin: Int, packed: Int, size: Int) throws -> Data {
        guard size > 0, packed > 0 else {
            if size == 0 { return Data() }
            throw XlsxError.damaged
        }
        // Буфер на байт больше заявленного: если распаковалось «с запасом» — запись длиннее, чем заявлено.
        let capacity = size + 1
        var out = Data(count: capacity)
        let written = out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress, let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, capacity, s + begin, packed, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw XlsxError.damaged }
        out.count = size
        return out
    }

    static func crc(_ d: Data) -> UInt32 {
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> UInt32 in
            var c = crc32(0, nil, 0)
            var rest = b.count
            var p = b.bindMemory(to: UInt8.self).baseAddress
            while rest > 0, let q = p {
                let step = min(rest, 1 << 30)
                c = crc32(c, q, uInt(step))
                p = q + step
                rest -= step
            }
            return UInt32(truncatingIfNeeded: c)
        }
    }
}
