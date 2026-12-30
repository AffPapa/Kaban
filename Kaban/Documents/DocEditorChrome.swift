// Общая обвязка открытого документа и таблицы: одна строка инструментов, значки одного размера, нижняя строка состояния.
import SwiftUI

/// Размеры строки инструментов: одни на таблицу и на текст.
enum DocBar {
    static let height: CGFloat = 38
    static let cell = CGSize(width: 26, height: 24)
    static let icon = Font.system(size: 13, weight: .regular)
    /// Высота шапки файла, строки формулы, строки листов и строки состояния.
    static let head: CGFloat = 44
    static let formula: CGFloat = 30
    static let tabs: CGFloat = 32
    static let status: CGFloat = 22
}

/// Рисунок значка в строке инструментов; включённый — с подложкой.
/// Один вид на тексты, таблицы и заметки (U9): нажатая кнопка оформления везде выглядит одинаково.
struct DocBarGlyph: View {
    let symbol: String
    var on = false
    /// Малая клетка — для узкой колонки заметок в окне.
    var small = false

    var body: some View {
        Image(systemName: symbol).font(small ? Font.system(size: 12) : DocBar.icon)
            .foregroundStyle(on ? Color.accentColor : Color.primary)
            .frame(width: small ? 21 : DocBar.cell.width, height: small ? 20 : DocBar.cell.height)
            .background(on ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 5))
    }
}

/// Кнопка-значок: подсказка и подпись для чтения с экрана — одни и те же слова.
struct DocBarButton: View {
    let symbol: String
    let title: LocalizedStringKey
    var on = false
    let action: () -> Void

    init(_ symbol: String, _ title: LocalizedStringKey, on: Bool = false, action: @escaping () -> Void) {
        (self.symbol, self.title, self.on, self.action) = (symbol, title, on, action)
    }

    var body: some View {
        Button(action: action) { DocBarGlyph(symbol: symbol, on: on) }
            .buttonStyle(.hitBorderless).help(title).accessibilityLabel(title)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Выпадающий список в строке инструментов: слово или значок со стрелкой.
struct DocBarMenu<Content: View>: View {
    let title: LocalizedStringKey
    var symbol: String?
    let help: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(content: content) {
            if let symbol { Label(title, systemImage: symbol).labelStyle(.iconOnly) } else { Text(title) }
        }
        .menuStyle(.button).buttonStyle(.bordered).fixedSize()
        .help(help).accessibilityLabel(title)
    }
}

/// Пункт списка с галочкой у выбранного.
struct DocMenuCheck: View {
    let title: LocalizedStringKey
    let on: Bool
    let action: () -> Void

    init(_ title: LocalizedStringKey, on: Bool, action: @escaping () -> Void) { (self.title, self.on, self.action) = (title, on, action) }

    var body: some View {
        Button(action: action) { if on { Label(title, systemImage: "checkmark") } else { Text(title) } }
    }
}

/// Черта между группами значков.
struct DocBarGap: View {
    var body: some View { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1, height: 16).accessibilityHidden(true) }
}

/// Что сказать о сохранности в нижней строке: слова раздела «Документы», значок и пояснение.
struct DocSaveStatus: Equatable {
    var text: String
    var symbol = "checkmark.circle"
    var hint = ""
}

private struct DocSaveStatusKey: EnvironmentKey { static let defaultValue: DocSaveStatus? = nil }
extension EnvironmentValues {
    var docSaveStatus: DocSaveStatus? {
        get { self[DocSaveStatusKey.self] }
        set { self[DocSaveStatusKey.self] = newValue }
    }
}

/// Самая нижняя строка: слева — сохранено ли, справа — счёт листов или слов.
struct DocStatusLine: View {
    @Environment(\.docSaveStatus) private var status
    var right: String?

    var body: some View {
        HStack(spacing: 6) {
            if let status {
                Image(systemName: status.symbol).font(.system(size: 10)).accessibilityHidden(true)
                Text(verbatim: status.text).help(status.hint)
            }
            Spacer(minLength: 8)
            if let right { Text(verbatim: right).monospacedDigit() }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        .padding(.horizontal, 12).frame(height: DocBar.status)
    }
}

/// Счёт слов и знаков: слово — подряд идущие буквы и цифры (дефис и апостроф внутри слова его не рвут); знаки —
/// с пробелами, без концов строк и картинок, как «Знаков (с пробелами)» в Word.
enum DocWordCount {
    struct Tally: Equatable, Sendable { var words = 0, characters = 0 }

    /// Выделения AppKit заданы в единицах UTF-16. Устаревшее после правки выделение пропускаем.
    static func selected(_ text: NSString, ranges: [NSRange]) -> Int? { selectedTally(text, ranges: ranges)?.words }

    static func selectedTally(_ text: NSString, ranges: [NSRange]) -> Tally? {
        var total = Tally()
        for range in ranges {
            guard range.length > 0, range.location >= 0, range.location <= text.length,
                  range.length <= text.length - range.location else { return nil }
            let t = tally(text, in: range)
            total.words += t.words
            total.characters += t.characters
        }
        return ranges.isEmpty ? nil : total
    }

    static func count(_ text: NSString) -> Int { tally(text).words }

    /// Один проход кусками по 4096 знаков, без копии текста. Латиница, цифры и кириллица узнаются сравнением —
    /// таблица букв системы спрашивается только для остального: на миллионе знаков это доли секунды, и те не на главном потоке.
    static func tally(_ text: NSString, in range: NSRange? = nil) -> Tally {
        let letters = CharacterSet.alphanumerics
        var out = Tally(), inside = false
        let end = range.map(NSMaxRange) ?? text.length
        var buffer = [unichar](repeating: 0, count: 4096), at = range?.location ?? 0
        while at < end {
            let take = min(buffer.count, end - at)
            text.getCharacters(&buffer, range: NSRange(location: at, length: take))
            for i in 0..<take {
                let c = buffer[i]
                let letter: Bool
                if c < 0x80 { letter = (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
                else if c >= 0x400 && c <= 0x481 { letter = true }
                else if c >= 0xD800 && c <= 0xDFFF { letter = true }
                else { letter = letters.contains(Unicode.Scalar(c) ?? " ") }
                if letter {
                    if !inside { out.words += 1; inside = true }
                } else if !(inside && (c == 0x2D || c == 0x27 || c == 0x2019)) {
                    inside = false
                }
                // Вторая половина знака из двух единиц, конец строки, разрыв страницы и место картинки знаками не считаются.
                if !(c >= 0xDC00 && c <= 0xDFFF), c != 10, c != 13, c != 12, c != 0x2028, c != 0x2029, c != 0xFFFC { out.characters += 1 }
            }
            at += take
        }
        return out
    }
}
