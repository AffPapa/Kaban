// Поле текстового документа: `NSTextView` на TextKit 1 поверх `model.storage`. Лист рисует само поле: текст стоит по
// центру полосой в ширину листа A4. Любая правка идёт через `shouldChangeText` / `didChangeText`, поэтому отменяется
// (`model.undo`) и доходит до хранилища (`model.touch()`).
import AppKit
import UniformTypeIdentifiers

/// Что сейчас под курсором — для кнопок панели.
struct DocTextState: Equatable {
    var style: DocParagraphStyle? = .normal
    var bold = false, italic = false, underline = false, strike = false
    var list: DocLists.Kind?
    var align = NSTextAlignment.natural
    var inTable = false
    var link: String?
    var color: String?
    /// Выделение маркером: «RRGGBB»; nil — нет.
    var highlight: String?
    var family = "Arial"       // = `DocLook.family`, `DocLook.size`: тот тип живёт на главном потоке, а это просто значения
    var size: CGFloat = 12
    /// Межстрочный интервал в долях строки.
    var line: CGFloat = 1.15
    var firstLine = false
}

@MainActor
final class DocTextController: ObservableObject {
    @Published fileprivate(set) var state = DocTextState()
    /// Открыто окошко адреса ссылки.
    @Published var editingLink = false
    weak var view: DocTextView?
    fileprivate func update(_ s: DocTextState) { if s != state { state = s } }
}

@MainActor
final class DocTextView: NSTextView, @MainActor NSLayoutManagerDelegate {
    /// Свой вид в буфере: внутри документов переносит всё оформление, включая уровни заголовков.
    static let ownType = NSPasteboard.PasteboardType("app.kaban.document-text")
    /// Открыть ссылку в профиле (подключает раздел «Документы»); nil — пункта «Открыть» нет. Сама ссылка не открывается никогда.
    static var openLink: ((URL, NSWindow?) -> Void)?

    let model: DocTextModel
    let controller: DocTextController
    /// Буфер обмена; в проверках — свой, именованный.
    var board = NSPasteboard.general
    /// Правке отказано — слова для человека.
    var onRefusal: ((String) -> Void)?
    private var fixing = false
    private var touched: NSRange?

    init(model: DocTextModel, controller: DocTextController) {
        self.model = model
        self.controller = controller
        DocLook.adopt(model.storage)
        for lm in model.storage.layoutManagers where lm.firstTextView == nil { model.storage.removeLayoutManager(lm) }
        let container = NSTextContainer(size: NSSize(width: DocLook.textWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let lm = DocScreenLayout()
        lm.allowsNonContiguousLayout = true
        lm.addTextContainer(container)
        model.storage.addLayoutManager(lm)
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 500), textContainer: container)
        lm.delegate = self
        controller.view = self
        isRichText = true
        importsGraphics = true
        allowsUndo = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        usesFontPanel = false
        usesRuler = false
        NoteMenuPolicy.harden(self)
        isContinuousSpellCheckingEnabled = true   // системная и локальная, текст никуда не уходит
        smartInsertDeleteEnabled = false
        usesAdaptiveColorMappingForDarkAppearance = true
        drawsBackground = true
        backgroundColor = .textBackgroundColor
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        // У открытого текста курсор стоит в начале: то, что наберут, и то, что покажет панель (шрифт, размер), — как у первой буквы.
        typingAttributes = model.storage.length == 0 ? DocLook.base() : model.storage.attributes(at: 0, effectiveRange: nil)
        linkTextAttributes = [.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        insertionPointColor = .controlAccentColor
        setAccessibilityLabel(String(localized: "Текст документа"))
        center()
    }

    required init?(coder: NSCoder) { fatalError() }
    override var undoManager: UndoManager? { model.undo }
    var storage: NSTextStorage { model.storage }
    private var text: NSString { storage.mutableString }

    // Хранилище живёт дольше поля: ушло из окна — отцепилось, вернулось — прицепилось (почему не в `deinit` — см. `NoteTextView`).
    private var layout: NSLayoutManager?
    func detach() {
        guard let lm = layoutManager, lm.textStorage === storage else { return }
        layout = lm
        storage.removeLayoutManager(lm)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, window != nil { detach() }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, let lm = layout, lm.textStorage == nil { layout = nil; storage.addLayoutManager(lm) }
        center()
    }

    // MARK: Лист

    static let sheetTop: CGFloat = 18
    private var sheet: NSRect {
        let w = min(DocLook.page.width, bounds.width)
        return NSRect(x: ((bounds.width - w) / 2).rounded(), y: Self.sheetTop, width: w, height: max(0, bounds.height - 2 * Self.sheetTop))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        center()
    }

    /// Полоса текста — по центру; в узком окне строка сужается вместе с ним.
    func center() {
        guard let container = textContainer else { return }
        let w = min(DocLook.textWidth, max(120, bounds.width - 32))
        if container.widthTracksTextView { container.widthTracksTextView = false }
        if abs(container.size.width - w) > 0.5 { container.size = NSSize(width: w, height: .greatestFiniteMagnitude) }
        let inset = NSSize(width: max(0, ((bounds.width - w) / 2).rounded(.down)), height: Self.sheetTop + min(40, max(16, (sheet.width - w) / 2)))
        if textContainerInset != inset { textContainerInset = inset }
    }

    override func drawBackground(in rect: NSRect) {
        (layoutManager as? DocScreenLayout)?.origin = textContainerOrigin
        DocLook.desk.setFill()
        rect.fill()
        // Пересечения может не быть: «пустой» прямоугольник с бесконечным началом не рисуем.
        let edge = sheet.insetBy(dx: -1, dy: -1).intersection(rect), paper = sheet.intersection(rect)
        DocLook.paperEdge.setFill()
        if !edge.isNull, !edge.isEmpty { edge.fill() }
        DocLook.paper.setFill()
        if !paper.isNull, !paper.isEmpty { paper.fill() }
    }

    /// Разрыв страницы на экране — просто новая строка: у поля одна полоса, и текст после разрыва иначе бы пропал.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction, forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        action.contains(.containerBreak) ? .lineBreak : action
    }

    // MARK: Правка

    override func shouldChangeText(in r: NSRange, replacementString s: String?) -> Bool {
        let added = (s as NSString?)?.length
        if let added, storage.length - r.length + added > DocLook.maxCharacters {
            onRefusal?(String(localized: "Документ слишком длинный: больше 4 миллионов знаков не поместится"))
            return false
        }
        guard super.shouldChangeText(in: r, replacementString: s) else { return false }
        let now = NSRange(location: r.location, length: added ?? r.length)
        touched = touched.map { NSUnionRange($0, now) } ?? now
        return true
    }

    override func didChangeText() {
        if !fixing, !model.undo.isUndoing, !model.undo.isRedoing, let t = touched {
            fixing = true
            let loc = min(t.location, storage.length)
            fixLists(NSRange(location: loc, length: min(t.length, storage.length - loc)))
            fixing = false
        }
        super.didChangeText()
        guard !fixing else { return }
        touched = nil
        model.touch()
        refreshState()
    }

    private func fixLists(_ range: NSRange) {
        let r = text.paragraphRange(for: range)
        let next = NSMaxRange(r)
        let near = !DocLists.lists(storage, at: r.location).isEmpty || !DocLists.lists(storage, at: next).isEmpty
        var marked = false
        if r.length > 0 { storage.enumerateAttribute(.docMarker, in: r) { v, _, stop in if v != nil { marked = true; stop.pointee = true } } }
        guard near || marked || r.length > 200 else { return }
        for (at, want) in DocLists.fixes(storage, in: r).reversed() {
            let p = text.paragraphRange(for: NSRange(location: min(at.location, storage.length), length: 0)).location
            let new = NSAttributedString(string: want, attributes: DocLists.markerAttributes(storage, paragraph: p, after: NSMaxRange(at)))
            if at.length == new.length, text.substring(with: at) == want {   // знаки верны, потеряна только пометка
                storage.addAttribute(.docMarker, value: true, range: at)
                continue
            }
            var sel = selectedRange()
            guard shouldChangeText(in: at, replacementString: want) else { continue }
            storage.replaceCharacters(in: at, with: new)
            let d = new.length - at.length
            if sel.location >= NSMaxRange(at) { sel.location += d } else if sel.location > at.location { sel.location = at.location + new.length }
            super.didChangeText()
            setSelectedRange(NSRange(location: min(sel.location, storage.length), length: min(sel.length, storage.length - min(sel.location, storage.length))))
        }
    }

    /// Заменить кусок оформленным текстом одной отменяемой правкой.
    @discardableResult
    func replace(_ r: NSRange, _ new: NSAttributedString, select: NSRange? = nil) -> Bool {
        guard shouldChangeText(in: r, replacementString: new.string) else { return false }
        storage.replaceCharacters(in: r, with: new)
        if let select { setSelectedRange(select) }
        didChangeText()
        return true
    }

    private func restyle(_ r: NSRange, _ body: () -> Void) {
        guard r.length > 0, shouldChangeText(in: r, replacementString: nil) else { return }
        storage.beginEditing()
        body()
        storage.endEditing()
        didChangeText()
    }

    override var typingAttributes: [NSAttributedString.Key: Any] {
        get { super.typingAttributes }
        set {
            var a = newValue
            a[.docMarker] = nil
            a[.attachment] = nil
            // Ссылка не «растёт», когда пишут сразу после неё.
            let at = selectedRange().location
            if a[.link] != nil, at >= storage.length || storage.attribute(.link, at: at, effectiveRange: nil) == nil { a[.link] = nil }
            if a[.foregroundColor] == nil { a[.foregroundColor] = NSColor.textColor }
            super.typingAttributes = a
        }
    }

    // MARK: Состояние панели

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting, !fixing { refreshState() }
    }

    private var attributesHere: [NSAttributedString.Key: Any] {
        let sel = selectedRange()
        guard sel.length > 0, sel.location < storage.length else { return typingAttributes }
        var at = sel.location
        let par = text.paragraphRange(for: NSRange(location: at, length: 0))
        at = max(at, min(DocLists.content(storage, par), NSMaxRange(sel) - 1))
        return storage.attributes(at: at, effectiveRange: nil)
    }

    private var paragraphHere: NSParagraphStyle? {
        let r = text.paragraphRange(for: NSRange(location: min(selectedRange().location, storage.length), length: 0))
        return r.length > 0 ? storage.attribute(.paragraphStyle, at: r.location, effectiveRange: nil) as? NSParagraphStyle : typingAttributes[.paragraphStyle] as? NSParagraphStyle
    }

    func refreshState() {
        guard layoutManager != nil, controller.view === self else { return }
        let a = attributesHere, p = paragraphHere
        let traits = (a[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
        var s = DocTextState()
        s.style = DocLook.style(of: p)
        s.bold = traits.contains(.bold)
        s.italic = traits.contains(.italic)
        s.underline = (a[.underlineStyle] as? Int ?? 0) != 0
        s.strike = (a[.strikethroughStyle] as? Int ?? 0) != 0
        s.list = p?.textLists.last.map(DocLists.kind)
        s.align = p?.alignment ?? .natural
        s.inTable = !(p?.textBlocks.isEmpty ?? true)
        s.link = (a[.link] as? URL)?.absoluteString ?? a[.link] as? String
        s.color = (a[.foregroundColor] as? NSColor).flatMap(DocLook.hex)
        s.highlight = (a[.backgroundColor] as? NSColor).flatMap(DocLook.hex)
        if let f = a[.font] as? NSFont { (s.family, s.size) = (f.familyName ?? DocLook.family, f.pointSize) }
        s.line = p.map { $0.lineHeightMultiple > 0 ? $0.lineHeightMultiple : 1 } ?? 1.15
        s.firstLine = p.map { $0.textLists.isEmpty && $0.firstLineHeadIndent > $0.headIndent + 0.5 } ?? false
        controller.update(s)
    }

    // MARK: Буквы

    /// Кусок выделения без знаков номеров.
    private func letters(_ r: NSRange) -> [NSRange] {
        var out: [NSRange] = []
        if r.length > 0 { storage.enumerateAttribute(.docMarker, in: r) { v, q, _ in if v == nil { out.append(q) } } }
        return out
    }

    func toggle(_ trait: NSFontTraitMask) {
        let on = trait == .boldFontMask ? controller.state.bold : controller.state.italic
        let m = NSFontManager.shared
        refont { on ? m.convert($0, toNotHaveTrait: trait) : m.convert($0, toHaveTrait: trait) }
    }

    /// Сменить шрифт выделенных букв (без выделения — того, что наберут дальше).
    private func refont(_ turn: (NSFont) -> NSFont) {
        let sel = selectedRange()
        if sel.length == 0 {
            typingAttributes[.font] = turn(typingAttributes[.font] as? NSFont ?? DocLook.font())
            refreshState()
            return
        }
        restyle(sel) {
            for part in letters(sel) {
                storage.enumerateAttribute(.font, in: part) { v, r, _ in storage.addAttribute(.font, value: turn(v as? NSFont ?? DocLook.font()), range: r) }
            }
        }
    }

    /// Шрифт: жирность, курсив и размер остаются прежними.
    func setFontFamily(_ family: String) {
        let m = NSFontManager.shared
        refont { f in
            let t = m.traits(of: f)
            return DocLook.font(f.pointSize, bold: t.contains(.boldFontMask), italic: t.contains(.italicFontMask), family: family)
        }
    }

    func setFontSize(_ size: CGFloat) {
        let s = min(max(size, DocLook.sizeLimits.lowerBound), DocLook.sizeLimits.upperBound)
        refont { NSFontManager.shared.convert($0, toSize: s) }
    }

    /// Выделение маркером: цвет фона под буквами; nil — убрать.
    func setHighlight(_ hex: String?) { set(.backgroundColor, hex.flatMap(DocLook.color(hex:))) }

    func toggleUnderline() { set(.underlineStyle, controller.state.underline ? nil : NSUnderlineStyle.single.rawValue) }
    func toggleStrike() { set(.strikethroughStyle, controller.state.strike ? nil : NSUnderlineStyle.single.rawValue) }
    /// Цвет букв; nil — обычный цвет темы.
    func setColor(_ hex: String?) { set(.foregroundColor, hex.flatMap(DocLook.color(hex:)) ?? NSColor.textColor) }

    private func set(_ key: NSAttributedString.Key, _ value: Any?) {
        let sel = selectedRange()
        if sel.length == 0 { typingAttributes[key] = value; refreshState(); return }
        restyle(sel) {
            for r in letters(sel) { if let value { storage.addAttribute(key, value: value, range: r) } else { storage.removeAttribute(key, range: r) } }
        }
    }

    // MARK: Абзацы

    /// Абзацы выделения; последний пустой абзац длины не имеет.
    private var paragraphs: [NSRange] {
        let whole = text.paragraphRange(for: selectedRange())
        var out: [NSRange] = [], p = whole.location
        repeat {
            let r = text.paragraphRange(for: NSRange(location: p, length: 0))
            out.append(r)
            p = NSMaxRange(r)
            if r.length == 0 { break }
        } while p < NSMaxRange(whole)
        return out
    }

    private func changeParagraphs(_ change: (NSMutableParagraphStyle) -> Void) {
        let whole = text.paragraphRange(for: selectedRange())
        func made(_ p: NSParagraphStyle?) -> NSParagraphStyle { let m = (p ?? DocLook.paragraph()).mutableCopy() as! NSMutableParagraphStyle; change(m); return m }
        if whole.length > 0 {
            restyle(whole) {
                storage.enumerateAttribute(.paragraphStyle, in: whole) { v, r, _ in storage.addAttribute(.paragraphStyle, value: made(v as? NSParagraphStyle), range: r) }
            }
        }
        typingAttributes[.paragraphStyle] = made(typingAttributes[.paragraphStyle] as? NSParagraphStyle)
        refreshState()
    }

    func setAlignment(to a: NSTextAlignment) { changeParagraphs { $0.alignment = a } }

    /// Межстрочный интервал: 1 — одинарный, 1.5 — полуторный, 2 — двойной.
    func setLineSpacing(_ k: CGFloat) { changeParagraphs { $0.lineHeightMultiple = min(max(k, 0.7), 4) } }

    /// Отступ первой строки («красная строка») у абзацев выделения. У пунктов списка место первой строки занято номером.
    func toggleFirstLine() {
        let on = controller.state.firstLine
        changeParagraphs { p in
            guard p.textLists.isEmpty else { return }
            p.firstLineHeadIndent = on ? p.headIndent : p.headIndent + DocLook.indentStep
        }
    }

    /// Отступ абзаца слева: шаг вправо или влево. Пункты списка меняют уровень вложенности.
    func shiftIndent(_ step: Int) {
        if shiftList(step) { return }
        changeParagraphs { p in
            guard p.textLists.isEmpty else { return }
            let first = p.firstLineHeadIndent - p.headIndent
            p.headIndent = min(max(0, p.headIndent + CGFloat(step) * DocLook.indentStep), DocLook.maxIndent)
            p.firstLineHeadIndent = max(0, p.headIndent + first)
        }
    }

    func setStyle(_ style: DocParagraphStyle) {
        let title = style == .title, level = title ? 0 : style.rawValue, m = NSFontManager.shared
        func font(_ f: NSFont?) -> NSFont {
            let italic = f.map { m.traits(of: $0).contains(.italicFontMask) } ?? false
            return DocLook.font(title ? DocLook.titleSize : level == 0 ? DocLook.size : DocLook.headingSize(level), bold: title || level > 0, italic: italic)
        }
        func made(_ old: NSParagraphStyle?) -> NSParagraphStyle {
            let p = title ? DocLook.titleParagraph() : DocLook.paragraph(level: level)
            guard let old else { return p }
            // «Название» встаёт по центру; обратно в обычный абзац — к левому краю, остальным стилям выравнивание остаётся.
            if !title { p.alignment = DocLook.isTitle(old) ? .natural : old.alignment }
            p.textBlocks = old.textBlocks
            return old.textLists.isEmpty ? p : DocLists.style(p, lists: old.textLists)
        }
        let whole = text.paragraphRange(for: selectedRange())
        if whole.length > 0 {
            restyle(whole) {
                storage.enumerateAttribute(.font, in: whole) { v, r, _ in storage.addAttribute(.font, value: font(v as? NSFont), range: r) }
                storage.enumerateAttribute(.paragraphStyle, in: whole) { v, r, _ in storage.addAttribute(.paragraphStyle, value: made(v as? NSParagraphStyle), range: r) }
            }
        }
        typingAttributes[.font] = font(typingAttributes[.font] as? NSFont)
        typingAttributes[.paragraphStyle] = made(typingAttributes[.paragraphStyle] as? NSParagraphStyle)
        refreshState()
    }

    // MARK: Списки

    /// Переписать абзацы выделения: `lists` решает, каким списком станет каждый (пусто — без списка).
    private func relist(_ lists: (_ old: [NSTextList], _ paragraph: Int) -> [NSTextList]) {
        let pars = paragraphs, sel = selectedRange()
        guard let first = pars.first, let last = pars.last else { return }
        let whole = NSUnionRange(first, last), out = NSMutableAttributedString()
        var start = sel.location, end = NSMaxRange(sel)
        for (i, par) in pars.enumerated() {
            let old = DocLists.lists(storage, at: par.location), new = lists(par.length > 0 ? old : (typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.textLists ?? [], i)
            let content = par.length > 0 ? DocLists.content(storage, par) : par.location
            let t = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: NSRange(location: content, length: NSMaxRange(par) - content)))
            let base = (t.length > 0 ? t.attribute(.paragraphStyle, at: 0, effectiveRange: nil) : typingAttributes[.paragraphStyle]) as? NSParagraphStyle ?? DocLook.paragraph()
            let style = DocLists.style(base, lists: new)
            var attributes = t.length > 0 ? t.attributes(at: 0, effectiveRange: nil) : typingAttributes
            for k in [NSAttributedString.Key.link, .attachment, .underlineStyle] { attributes[k] = nil }
            attributes[.paragraphStyle] = style
            t.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: t.length))
            if !new.isEmpty {
                attributes[.docMarker] = true
                t.insert(NSAttributedString(string: "\t•\t", attributes: attributes), at: 0)   // точный номер поставит `fixLists`
            } else if par.length == 0 { attributes[.docMarker] = nil; typingAttributes = attributes }
            let d = t.length - par.length
            if i == 0 { start = max(whole.location + (t.length - (NSMaxRange(par) - content)), sel.location + d) }
            end += d
            out.append(t)
        }
        replace(whole, out, select: NSRange(location: start, length: sel.length == 0 ? 0 : max(0, end - start)))
        if storage.length == 0 || selectedRange().location == storage.length, out.length == 0 {
            typingAttributes[.paragraphStyle] = DocLists.style(typingAttributes[.paragraphStyle] as? NSParagraphStyle ?? DocLook.paragraph(), lists: [])
        }
        refreshState()
    }

    /// Списки соседнего пункта: новый пункт продолжает их, а не начинает счёт заново.
    private func neighbour(_ kind: DocLists.Kind) -> [NSTextList]? {
        let whole = text.paragraphRange(for: selectedRange())
        var near: [[NSTextList]] = []
        if whole.location > 0 { near.append(DocLists.lists(storage, at: whole.location - 1)) }
        near.append(DocLists.lists(storage, at: NSMaxRange(whole)))
        return near.first { $0.last.map(DocLists.kind) == kind }
    }

    func toggleList(_ kind: DocLists.Kind) {
        if controller.state.list == kind { relist { _, _ in [] }; return }
        let root = neighbour(kind)?.first ?? DocLists.fresh(kind, level: 0)
        var made: [Int: NSTextList] = [0: root]
        relist { old, _ in
            guard old.count > 1 else { return [root] }
            return (0..<old.count).map { k in
                if made[k] == nil { made[k] = DocLists.fresh(kind, level: k) }
                return made[k]!
            }
        }
    }

    /// Вложенность: +1 или −1. false — в выделении нет ни одного пункта списка.
    @discardableResult
    func shiftList(_ step: Int) -> Bool {
        let pars = paragraphs
        guard pars.contains(where: { !DocLists.lists(storage, at: $0.location).isEmpty }) else { return false }
        // Уже существующий вложенный список этого места (у пункта выше) продолжается.
        var above: [NSTextList] = pars[0].location > 0 ? DocLists.lists(storage, at: pars[0].location - 1) : []
        relist { old, _ in
            guard let last = old.last else { return [] }
            var new = old
            if step < 0 { if old.count > 1 { new.removeLast() } } else if old.count <= DocLists.maxLevel {
                new = above.count > old.count && above[old.count - 1] === last ? Array(above.prefix(old.count + 1)) : old + [DocLists.fresh(DocLists.kind(last), level: old.count)]
            }
            above = new
            return new
        }
        return true
    }

    // MARK: Клавиши правки

    override func insertNewline(_ sender: Any?) {
        let sel = selectedRange(), par = text.paragraphRange(for: NSRange(location: sel.location, length: 0))
        let lists = DocLists.lists(storage, at: par.location), content = DocLists.content(storage, par)
        if !lists.isEmpty, sel.location >= content, NSMaxRange(sel) <= NSMaxRange(par) {
            let body = text.substring(with: NSRange(location: content, length: NSMaxRange(par) - content))
            if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, sel.length == 0 {
                if lists.count > 1 { shiftList(-1) } else { relist { _, _ in [] } }
                return
            }
            var a = typingAttributes
            a[.link] = nil
            a[.paragraphStyle] = storage.attribute(.paragraphStyle, at: par.location, effectiveRange: nil)
            let new = NSMutableAttributedString(string: "\n", attributes: a)
            new.append(NSAttributedString(string: "\t•\t", attributes: a.merging([.docMarker: true]) { $1 }))
            replace(sel, new, select: NSRange(location: sel.location + new.length, length: 0))
            scrollRangeToVisible(selectedRange())
            return
        }
        // После заголовка идёт обычный абзац.
        let end = NSMaxRange(par) - (par.length > 0 && text.character(at: NSMaxRange(par) - 1) == 10 ? 1 : 0)
        if DocLook.level(paragraphHere) > 0 || DocLook.isTitle(paragraphHere), sel.length == 0, sel.location == end, sel.location > par.location {
            let p = DocLook.paragraph()
            p.textBlocks = paragraphHere?.textBlocks ?? []
            let plain = DocLook.base().merging([.paragraphStyle: p]) { $1 }
            let tail = NSRange(location: end, length: NSMaxRange(par) - end)
            let new = NSMutableAttributedString(string: "\n", attributes: typingAttributes)
            if tail.length > 0 { new.append(NSAttributedString(string: "\n", attributes: plain)) }
            replace(tail, new, select: NSRange(location: end + 1, length: 0))
            typingAttributes = plain
            refreshState()
            return
        }
        super.insertNewline(sender)
    }

    override func insertTab(_ sender: Any?) {
        if moveInTable(1) || shiftList(1) { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if moveInTable(-1) || shiftList(-1) { return }
        super.insertBacktab(sender)
    }

    override func deleteBackward(_ sender: Any?) {
        if clearCells() { return }
        let sel = selectedRange()
        if sel.length == 0, sel.location <= storage.length {
            let par = text.paragraphRange(for: NSRange(location: sel.location, length: 0)), lists = DocLists.lists(storage, at: par.location)
            if !lists.isEmpty, sel.location <= DocLists.content(storage, par) {
                if lists.count > 1 { shiftList(-1) } else { relist { _, _ in [] } }
                return
            }
            if sel.location == par.location, sel.location > 0, edgeOfCell(sel.location) {
                // Начало ячейки или абзац сразу за таблицей: склейка испортила бы таблицу.
                if DocTable.blocks(storage, at: sel.location).isEmpty { setSelectedRange(NSRange(location: sel.location - 1, length: 0)) }
                return
            }
        }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        if clearCells() { return }
        let sel = selectedRange()
        if sel.length == 0, sel.location < storage.length, text.character(at: sel.location) == 10 {
            let next = sel.location + 1
            if edgeOfCell(next) { return }
            if next < storage.length {
                let par = text.paragraphRange(for: NSRange(location: next, length: 0)), content = DocLists.content(storage, par)
                if content > next { replace(NSRange(location: sel.location, length: content - sel.location), NSAttributedString(), select: sel); return }
            }
        }
        super.deleteForward(sender)
    }

    /// Между этим знаком и предыдущим проходит граница ячейки.
    private func edgeOfCell(_ at: Int) -> Bool {
        let a = DocTable.blocks(storage, at: at - 1), b = DocTable.blocks(storage, at: at)
        return a.count != b.count || zip(a, b).contains { $0 !== $1 }
    }

    /// Выделение проходит через несколько ячеек одной таблицы: в каждой стирается только выделенное, а сетка остаётся.
    /// Невыделенные слова по краям целы: в буфер при «Вырезать» они не попадали.
    private func clearCells() -> Bool {
        let sel = selectedRange()
        guard sel.length > 0, let table = DocTable.tableRange(storage, at: sel.location), NSMaxRange(sel) <= NSMaxRange(table), sel != table,
              let first = DocTable.cellRange(storage, at: sel.location), NSMaxRange(sel) > NSMaxRange(first) else { return false }
        var parts: [NSRange] = [], p = sel.location
        while p < NSMaxRange(sel), let c = DocTable.cellRange(storage, at: p) {
            // Последний перевод строки ячейки — её граница: он не стирается никогда.
            let inside = NSRange(location: c.location, length: c.length - 1)
            var part = NSIntersectionRange(sel, inside)
            // Кусок, задевший вложенную таблицу, берёт её целиком: половина вложенной таблицы — уже не таблица.
            for at in [part.location, NSMaxRange(part) - 1] where part.length > 0 && DocTable.blocks(storage, at: at).count > 1 {
                if let nested = DocTable.tableRange(storage, at: at, depth: 1) { part = NSIntersectionRange(NSUnionRange(part, nested), inside) }
            }
            if part.length > 0 { parts.append(part) }
            p = NSMaxRange(c)
        }
        model.undo.beginUndoGrouping()
        for r in parts.reversed() { replace(r, NSAttributedString()) }
        model.undo.endUndoGrouping()
        setSelectedRange(NSRange(location: min(sel.location, storage.length), length: 0))
        return true
    }

    /// Куда ложится вставка. Выделение через несколько ячеек сначала стирается по ячейкам (сетка цела), и вставка
    /// идёт в первую из них: замена всего выделенного разом стёрла бы границы ячеек.
    private func landing() -> NSRange {
        _ = clearCells()
        return selectedRange()
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        // Очистка ячеек сдвигает текст: прежний явный диапазон после неё показывал бы на чужие слова или за конец.
        if replacementRange.location == NSNotFound || replacementRange == selectedRange(), clearCells() {
            super.insertText(string, replacementRange: selectedRange())
            return
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    /// Курсор не встаёт внутрь номера пункта.
    override func selectionRange(forProposedRange proposed: NSRange, granularity: NSSelectionGranularity) -> NSRange {
        let r = super.selectionRange(forProposedRange: proposed, granularity: granularity)
        guard r.length == 0, r.location < storage.length else { return r }
        let content = DocLists.content(storage, text.paragraphRange(for: NSRange(location: r.location, length: 0)))
        return r.location < content ? NSRange(location: content, length: 0) : r
    }

    override func moveLeft(_ sender: Any?) {
        let sel = selectedRange()
        if sel.length == 0 {
            let par = text.paragraphRange(for: NSRange(location: sel.location, length: 0))
            if par.location < sel.location, sel.location == DocLists.content(storage, par) { setSelectedRange(NSRange(location: max(0, par.location - 1), length: 0)); return }
        }
        super.moveLeft(sender)
    }

    // MARK: Таблица

    func insertTable(rows: Int, columns: Int) {
        guard !controller.state.inTable else { return }
        let par = text.paragraphRange(for: NSRange(location: selectedRange().location, length: 0))
        let blank = text.substring(with: par).trimmingCharacters(in: .newlines).isEmpty
        let at = blank ? par.location : NSMaxRange(par), out = NSMutableAttributedString()
        if !blank, !text.substring(with: par).hasSuffix("\n") { out.append(NSAttributedString(string: "\n", attributes: DocLook.base())) }
        let first = at + out.length
        out.append(DocTable.empty(rows: rows, columns: columns).build())
        // После таблицы всегда есть обычный абзац, иначе из неё некуда выйти.
        if at >= storage.length || !DocTable.blocks(storage, at: at).isEmpty { out.append(NSAttributedString(string: "\n", attributes: DocLook.base())) }
        replace(NSRange(location: at, length: 0), out, select: NSRange(location: first, length: 0))
        refreshState()
    }

    enum TableEdit { case addRow, addColumn, deleteRow, deleteColumn, deleteTable }

    func editTable(_ edit: TableEdit) {
        let at = selectedRange().location
        guard let here = DocTable.blocks(storage, at: at).first, let (found, range) = DocTable.read(storage, at: at) else { return }
        var table = found
        var goal = (row: here.startingRow, column: here.startingColumn)
        switch edit {
        case .addRow: let r = here.startingRow + here.rowSpan - 1; table.addRow(after: r); goal.row = r + 1
        case .addColumn: let c = here.startingColumn + here.columnSpan - 1; guard table.widths.count < 20 else { return }; table.addColumn(after: c); goal.column = c + 1
        case .deleteRow where table.rows > 1: table.deleteRow(here.startingRow); goal.row = min(goal.row, table.rows - 1)
        case .deleteColumn where table.widths.count > 1: table.deleteColumn(here.startingColumn); goal.column = min(goal.column, table.widths.count - 1)
        default:
            replace(range, NSAttributedString(), select: NSRange(location: range.location, length: 0))
            typingAttributes = DocLook.base()
            refreshState()
            return
        }
        replace(range, table.build(), select: NSRange(location: range.location, length: 0))
        var p = range.location
        while p < storage.length, let c = DocTable.cellRange(storage, at: p), let b = DocTable.blocks(storage, at: p).first {
            if b.startingRow >= goal.row, b.startingColumn >= goal.column { break }
            p = NSMaxRange(c)
        }
        setSelectedRange(NSRange(location: min(p, storage.length), length: 0))
        refreshState()
    }

    /// Tab и ⇧Tab ходят по ячейкам; Tab в последней ячейке добавляет строку.
    private func moveInTable(_ step: Int) -> Bool {
        let at = min(selectedRange().location, storage.length)
        guard let cell = DocTable.cellRange(storage, at: at), let table = DocTable.tableRange(storage, at: at) else { return false }
        let target = step > 0 ? NSMaxRange(cell) : cell.location - 1
        if step > 0, target >= NSMaxRange(table) {
            editTable(.addRow)
            if let t = DocTable.tableRange(storage, at: selectedRange().location), let first = DocTable.blocks(storage, at: selectedRange().location).first {
                var p = t.location   // курсор — в первую ячейку новой строки
                while p < NSMaxRange(t), let c = DocTable.cellRange(storage, at: p), let b = DocTable.blocks(storage, at: p).first {
                    if b.startingRow == first.startingRow { break }
                    p = NSMaxRange(c)
                }
                setSelectedRange(NSRange(location: p, length: 0))
            }
            return true
        }
        guard target >= table.location, let next = DocTable.cellRange(storage, at: target) else { return true }
        setSelectedRange(NSRange(location: next.location, length: max(0, next.length - 1)))
        scrollRangeToVisible(selectedRange())
        return true
    }

    // MARK: Ссылка и картинка

    /// Ссылка на выделенное; без выделения — вставляется сам адрес. false — адрес не подходит.
    @discardableResult
    func setLink(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard let url = DocLook.link(t) ?? (t.contains(".") && !t.contains(":") ? DocLook.link("https://" + t) : nil) else { return false }
        let r = linkRange ?? selectedRange()
        if r.length == 0 {
            var a = typingAttributes
            a[.link] = url
            replace(r, NSAttributedString(string: t, attributes: a), select: NSRange(location: r.location + (t as NSString).length, length: 0))
        } else { restyle(r) { for part in letters(r) { storage.addAttribute(.link, value: url, range: part) } } }
        return true
    }

    func removeLink() { if let r = linkRange ?? (selectedRange().length > 0 ? selectedRange() : nil) { restyle(r) { storage.removeAttribute(.link, range: r) } } }

    /// Вся ссылка под курсором; если выделен другой текст — nil.
    private var linkRange: NSRange? {
        let sel = selectedRange()
        guard storage.length > 0 else { return nil }
        for at in [sel.location, sel.location - 1] where at >= 0 && at < storage.length {
            var r = NSRange()
            if storage.attribute(.link, at: at, longestEffectiveRange: &r, in: NSRange(location: 0, length: storage.length)) != nil, NSMaxRange(sel) <= NSMaxRange(r) { return r }
        }
        return nil
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        setSelectedRange(NSRange(location: charIndex, length: 0))
        refreshState()
        controller.editingLink = true
    }

    @discardableResult
    func insertPicture(_ data: Data, name: String) -> Bool {
        guard let a = DocImages.attachment(data, name: name) else {
            onRefusal?(String(localized: "Картинку вставить не удалось: подойдут PNG, JPEG, GIF, TIFF, BMP и HEIC до 50 МБ"))
            return false
        }
        model.undo.beginUndoGrouping()
        defer { model.undo.endUndoGrouping() }
        let sel = landing()
        var attributes = typingAttributes
        attributes[.link] = nil
        attributes[.attachment] = a
        return replace(sel, NSAttributedString(string: "\u{FFFC}", attributes: attributes), select: NSRange(location: sel.location + 1, length: 0))
    }

    // MARK: Буфер обмена

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.ownType, .rtfd, .rtf, .string] }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.ownType, .rtfd, .rtf, .fileURL, .png, .tiff, .string] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { readablePasteboardTypes }

    /// Принимает ли буфер этот вид (в проверках подменяется отказом).
    var boardTakes: (NSPasteboard.PasteboardType) -> Bool = { _ in true }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let r = selectedRange()
        guard r.length > 0, boardTakes(type) else { return false }
        let part = storage.attributedSubstring(from: r), all = NSRange(location: 0, length: part.length)
        switch type {
        case Self.ownType, .rtfd: return part.rtfd(from: all, documentAttributes: [:]).map { pboard.setData($0, forType: type) } ?? false
        case .rtf: return DocTextFormats.rtf(part).map { pboard.setData($0, forType: .rtf) } ?? false
        case .string: return pboard.setString(DocTextFormats.plain(part), forType: .string)
        default: return false
        }
    }

    /// Положить выделенное в буфер. true — там есть вид, в котором выделенное цело: свой и RTFD несут всё, RTF и
    /// голый текст — только когда в выделенном нет картинок.
    @discardableResult
    private func copySelection() -> Bool {
        let sel = selectedRange()
        guard sel.length > 0 else { return false }
        board.declareTypes(writablePasteboardTypes, owner: nil)
        let done = writablePasteboardTypes.filter { writeSelection(to: board, type: $0) }
        if done.contains(Self.ownType) || done.contains(.rtfd) { return true }
        return !done.isEmpty && !storage.containsAttachments(in: sel)
    }

    override func copy(_ sender: Any?) { copySelection() }

    override func cut(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        // Буфер не принял выделенное — оно остаётся на месте: иначе «Вырезать» стёрло бы его без следа.
        guard copySelection() else { onRefusal?(String(localized: "Не вырезано: буфер обмена не принял выделенное. Оно осталось на месте.")); return }
        if !clearCells() { replace(selectedRange(), NSAttributedString(), select: NSRange(location: selectedRange().location, length: 0)) }
    }

    override func paste(_ sender: Any?) { for t in readablePasteboardTypes where board.types?.contains(t) == true { if readSelection(from: board, type: t) { return } } }

    override func pasteAsPlainText(_ sender: Any?) { if let s = board.string(forType: .string) { insertPlain(s) } }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    /// false — вставлять нечего (после чистки пусто): выделенное остаётся как было.
    @discardableResult
    private func insertPlain(_ s: String) -> Bool {
        let clean = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").filter { $0 != "\0" && $0 != "\u{FFFC}" }
        guard !clean.isEmpty else { return false }
        model.undo.beginUndoGrouping()
        defer { model.undo.endUndoGrouping() }
        let sel = landing()
        var a = typingAttributes
        a[.link] = nil
        return replace(sel, NSAttributedString(string: clean, attributes: a), select: NSRange(location: sel.location + (clean as NSString).length, length: 0))
    }

    /// Вставка и перетаскивание. HTML не разбирается никогда: с сайта берём RTF, который кладёт система, либо голый текст.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        switch type {
        case Self.ownType:
            guard let d = pboard.data(forType: type), DocDisk.isWholeRTFD(d), let t = NSAttributedString(rtfd: d, documentAttributes: nil) else { return false }
            return insertRich(NSMutableAttributedString(attributedString: t), foreign: false)
        case .rtfd, .rtf:
            guard let d = pboard.data(forType: type), d.count <= DocTextFormats.maxFile,
                  let t = type == .rtf ? DocTextFormats.readRTF(d) : DocDisk.isWholeRTFD(d) ? NSAttributedString(rtfd: d, documentAttributes: nil) : nil, t.length > 0 else { return false }
            return insertRich(NSMutableAttributedString(attributedString: t), foreign: true)
        case .fileURL:
            let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            let pictures = urls.filter { DocImages.types[$0.pathExtension.lowercased()] != nil }
            guard !pictures.isEmpty else { return false }
            return pictures.map { u in DocImages.load(u).map { insertPicture($0, name: u.lastPathComponent) } ?? false }.contains(true)
        case .png, .tiff:
            return pboard.data(forType: type).map { insertPicture($0, name: "") } ?? false
        case .string:
            guard let s = pboard.string(forType: .string) else { return false }
            return insertPlain(s)
        default: return false
        }
    }

    private func insertRich(_ t: NSMutableAttributedString, foreign: Bool) -> Bool {
        if foreign { DocPaste.clean(t) }
        // Вложение, которое не картинка, внутрь не берём.
        var strange: [NSRange] = []
        t.enumerateAttribute(.attachment, in: NSRange(location: 0, length: t.length)) { v, r, _ in
            if let a = v as? NSTextAttachment, DocImages.data(a).flatMap(DocImages.info) == nil { strange.append(r) }
        }
        strange.reversed().forEach { t.deleteCharacters(in: $0) }
        // После чистки вставлять нечего: выделенное не трогаем (замена пустым текстом стёрла бы его), пробуем другой вид буфера.
        guard t.length > 0 else {
            if !strange.isEmpty { onRefusal?(String(localized: "Вложение не вставлено: в документ берутся текст и картинки.")) }
            return false
        }
        DocLook.adopt(t)
        model.undo.beginUndoGrouping()
        defer { model.undo.endUndoGrouping() }
        let sel = landing()
        // Внутри ячейки таблица в таблице не нужна: вставляется её текст, а рамка — от ячейки.
        if let here = paragraphHere, !here.textBlocks.isEmpty {
            t.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: t.length)) { v, r, _ in
                let p = ((v as? NSParagraphStyle) ?? DocLook.paragraph()).mutableCopy() as! NSMutableParagraphStyle
                p.textBlocks = here.textBlocks
                t.addAttribute(.paragraphStyle, value: p, range: r)
            }
        }
        return replace(sel, t, select: NSRange(location: sel.location + t.length, length: 0))
    }

    // MARK: Клавиши, меню, печать

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        return key(event.keyCode, event.modifierFlags.intersection([.command, .shift, .option, .control])) || super.performKeyEquivalent(with: event)
    }

    /// По коду клавиши, а не по букве: при русской раскладке ⌘B приходит как «⌘И».
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
        switch (flags, code) {
        case (.command, 11): toggle(.boldFontMask)
        case (.command, 34): toggle(.italicFontMask)
        case (.command, 32): toggleUnderline()
        case (.command, 40): controller.editingLink = true
        case (.command, 3): find(.showFindInterface)
        case ([.command, .option], 3): find(.showReplaceInterface)
        case (.command, 5): find(.nextMatch)
        case ([.command, .shift], 5): find(.previousMatch)
        case (.command, 6): model.undo.undo()
        case ([.command, .shift], 6): model.undo.redo()
        case ([.command, .shift, .option], 9): pasteAsPlainText(nil)
        case (.command, 1): DocumentsModel.shared.saveNow()            // ⌘S
        case ([.command, .option, .shift], 1): DocumentsModel.shared.saveAs()   // ⌥⇧⌘S
        case (.command, 35): printDocument()
        case ([.command, .option], 29): setStyle(.normal)
        case ([.command, .option], 18): setStyle(.heading1)
        case ([.command, .option], 19): setStyle(.heading2)
        case ([.command, .option], 20): setStyle(.heading3)
        case ([.command, .shift], 7): toggleStrike()                    // ⇧⌘X, как в Word
        default: return false
        }
        return true
    }

    func find(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        performTextFinderAction(item)
    }

    func printDocument() {
        guard let window else { return }
        DocPages(storage).printOperation().runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
    override func printView(_ sender: Any?) { printDocument() }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = super.menu(for: event) else { return nil }
        NoteMenuPolicy.clean(menu)
        return menu
    }
    override func quickLook(with event: NSEvent) {}
    /// «Службы» из меню программы получили бы выделенный текст (в том числе для поиска в сети мимо прокси).
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? { nil }
    override func showDefinition(for attrString: NSAttributedString?, at textBaselineOrigin: NSPoint) {}
}

/// Раскладка на экране (U9). Маркер — по высоте букв своей строки, а не всей строки с отступами абзаца; в тёмной теме
/// он остаётся чистым цветом, а обычные (светлые) буквы на нём рисуются тёмными — иначе их не прочесть.
/// В файл цвет идёт как есть; печать и .pdf (`DocPages`) рисуются светлой темой и своей раскладкой.
final class DocScreenLayout: NSLayoutManager {
    /// Где на поле начинается текст: ставит само поле перед рисованием.
    var origin = NSPoint.zero
    private static var dark: Bool { NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange, color: NSColor) {
        var rects = (0..<rectCount).map { rectArray[$0] }
        for i in rects.indices { rects[i] = marker(rects[i]) }
        // Система в тёмной теме сама приглушает маркер; возвращаем цвет из документа. Выделение текста не трогаем.
        let own = charRange.location < (textStorage?.length ?? 0) ? textStorage?.attribute(.backgroundColor, at: charRange.location, effectiveRange: nil) as? NSColor : nil
        let marker = Self.dark && color != .selectedTextBackgroundColor && color != .unemphasizedSelectedTextBackgroundColor ? own : nil
        marker?.setFill()
        rects.withUnsafeBufferPointer { p in
            guard let base = p.baseAddress else { return }
            super.fillBackgroundRectArray(base, count: rectCount, forCharacterRange: charRange, color: marker ?? color)
        }
        if marker != nil { color.setFill() }
    }

    /// Полоса маркера: от верха самых высоких букв строки до низа их хвостов.
    private func marker(_ r: NSRect) -> NSRect {
        guard let box = textContainers.first, let storage = textStorage, numberOfGlyphs > 0 else { return r }
        let g = glyphIndex(for: NSPoint(x: r.midX - origin.x, y: r.midY - origin.y), in: box)
        guard g < numberOfGlyphs else { return r }
        let c = characterIndexForGlyph(at: g)
        guard c < storage.length, let font = storage.attribute(.font, at: c, effectiveRange: nil) as? NSFont else { return r }
        let frag = lineFragmentRect(forGlyphAt: g, effectiveRange: nil), base = frag.minY + origin.y + location(forGlyphAt: g).y
        let top = max(r.minY, base - font.ascender - 1), bottom = min(r.maxY, base - font.descender + 1)
        guard bottom > top else { return r }
        return NSRect(x: r.minX, y: top, width: r.width, height: bottom - top)
    }

    override func showCGGlyphs(_ glyphs: UnsafePointer<CGGlyph>, positions: UnsafePointer<CGPoint>, count glyphCount: Int, font: NSFont, textMatrix: CGAffineTransform,
                               attributes: [NSAttributedString.Key: Any], in context: CGContext) {
        // Обычный цвет букв в тёмной теме — светлый: на маркере рисуем их тёмными. Свой цвет букв не трогаем.
        if Self.dark, attributes[.backgroundColor] != nil, (attributes[.foregroundColor] as? NSColor).map({ $0 == .textColor || $0 == .labelColor }) ?? true {
            context.setFillColor(NSColor(white: 0.08, alpha: 1).cgColor)
        }
        super.showCGGlyphs(glyphs, positions: positions, count: glyphCount, font: font, textMatrix: textMatrix, attributes: attributes, in: context)
    }
}

// MARK: - Вставка чужого

@MainActor
enum DocPaste {
    /// Чужой текст (сайт, письмо) → стиль документа: остаются жирный, курсив, подчёркнутый, ссылки, списки и таблицы;
    /// шрифт, размер, цвет, фон и отступы — наши.
    static func clean(_ t: NSMutableAttributedString) {
        let all = NSRange(location: 0, length: t.length), m = NSFontManager.shared
        t.enumerateAttributes(in: all) { a, r, _ in
            let traits = (a[.font] as? NSFont).map(m.traits(of:)) ?? [], old = a[.paragraphStyle] as? NSParagraphStyle
            let level = DocLook.level(old), p = DocLook.paragraph(level: level)
            p.alignment = old?.alignment ?? .natural
            var new: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.textColor]
            new[.font] = DocLook.font(level > 0 ? DocLook.headingSize(level) : DocLook.size, bold: level > 0 || traits.contains(.boldFontMask), italic: traits.contains(.italicFontMask))
            new[.paragraphStyle] = DocLists.style(p, lists: old?.textLists ?? []).with(blocks: old?.textBlocks ?? [])
            new[.link] = a[.link]
            new[.attachment] = a[.attachment]
            if a[.link] == nil { new[.underlineStyle] = a[.underlineStyle] }
            new[.strikethroughStyle] = a[.strikethroughStyle]
            t.setAttributes(new, range: r)
        }
        // Таблица с сайта собирается заново: по ширине листа и с нашими рамками.
        var p = t.length
        while p > 0 {
            guard !DocTable.blocks(t, at: p - 1).isEmpty else { p = t.ns.paragraphRange(for: NSRange(location: p - 1, length: 0)).location; continue }
            guard let (found, range) = DocTable.read(t, at: p - 1) else { return }
            var table = found
            let total = table.widths.reduce(0, +), k = DocLook.textWidth / max(1, total)
            table.widths = table.widths.map { max(12, $0 * k) }
            for i in table.cells.indices { table.cells[i].fill = nil }
            t.replaceCharacters(in: range, with: table.build())
            p = range.location
        }
    }
}

private extension NSMutableParagraphStyle {
    func with(blocks: [NSTextBlock]) -> NSMutableParagraphStyle { textBlocks = blocks; return self }
}
