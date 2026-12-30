// Копирование паролей и кодов в буфер с отметкой «скрытое» — для программ, которые хранят историю буфера.
import AppKit

extension NSPasteboard {
    /// Пометка «скрытое» (соглашение nspasteboard.org): менеджеры буфера обмена такие записи не сохраняют в историю.
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    /// Скрытое остаётся на этом Mac: общий буфер обмена Apple не передаёт его на iPhone и другие Mac владельца.
    static let concealedOptions: NSPasteboard.ContentsOptions = [.currentHostOnly]

    /// Положить в буфер пароль или куки входа: обычная строка для вставки + пометка «скрытое».
    /// Вставке на этом Mac (в Kaban и в другие программы) пометки не мешают.
    func putConcealed(_ text: String) {
        prepareForNewContents(with: Self.concealedOptions)   // очищает буфер, как `clearContents()`, и ставит «только этот Mac»
        declareTypes([.string, Self.concealedType], owner: nil)
        setString(text, forType: .string)
        setString("", forType: Self.concealedType)
    }
}
