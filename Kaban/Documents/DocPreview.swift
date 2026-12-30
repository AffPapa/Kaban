// Просмотр файлов, у которых в Kaban нет своего редактора. PDF — `PDFView`: нажатую ссылку видно и её можно не пустить.
// Остальное (картинки, .xls, .pptx, Pages, Numbers, Keynote) — системный просмотр по копии внутри Kaban.
import AppKit
import PDFKit
import Quartz
import SwiftUI

struct DocPreview: View {
    let url: URL
    var body: some View {
        if url.pathExtension == "pdf" { DocPDFView(url: url) } else { DocQuickLook(url: url) }
    }
}

struct DocQuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        // Системный вид создаётся необязательным: не дали — на его месте пусто, а не падение.
        guard let v = QLPreviewView(frame: .zero, style: .normal) else { return NSView() }
        v.shouldCloseWithWindow = false   // пульт закрывают и открывают снова: закрытый вид показать нельзя
        v.autostarts = false
        v.previewItem = url as NSURL
        return Shield(v)
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let v = (view as? Shield)?.inner, (v.previewItem?.previewItemURL ?? nil) != url else { return }
        v.previewItem = url as NSURL
    }

    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? Shield)?.inner.close() }

    /// Нажатую в файле ссылку система отдала бы другому браузеру, с настоящего адреса человека, и перехватить её там
    /// нельзя. Поэтому поверх просмотра — прозрачный вид: прокрутка и увеличение проходят, щелчки — нет.
    final class Shield: NSView {
        let inner: QLPreviewView
        private var told = false

        init(_ inner: QLPreviewView) {
            self.inner = inner
            super.init(frame: .zero)
            inner.autoresizingMask = [.width, .height]
            addSubview(inner)
        }
        required init?(coder: NSCoder) { nil }

        static func passes(_ type: NSEvent.EventType?) -> Bool {
            switch type { case .scrollWheel, .magnify, .smartMagnify, .swipe: true; default: false }
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let hit = super.hitTest(point) else { return nil }
            return Self.passes(NSApp.currentEvent?.type) ? hit : self
        }
        override var acceptsFirstResponder: Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            guard !told else { return }
            told = true
            Toast.show(verbatim: String(localized: "Это просмотр: ссылки внутри файла не открываются, чтобы не выдать ваш адрес"), in: window)
        }
        override func rightMouseDown(with event: NSEvent) {}
        override func otherMouseDown(with event: NSEvent) {}

        // Клавиатура и VoiceOver. Фокус внутри системного вида — это ссылка, которую можно нажать клавишей:
        // фокус забираем себе, а внутрь отдаём только клавиши прокрутки. Для VoiceOver просмотр — одна картинка.
        private var monitor: Any?
        private var forwarding = false

        static func scrolls(_ key: UInt16) -> Bool { [123, 124, 125, 126, 116, 121, 115, 119, 49].contains(key) }

        /// Клавиша нажата, когда фокус внутри просмотра: true — фокус надо забрать, а клавишу не пускать.
        static func steals(focus: NSResponder?, inside inner: NSView, shield: NSView) -> Bool {
            guard let v = focus as? NSView, v !== shield else { return false }
            return v === inner || v.isDescendant(of: inner)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                MainActor.assumeIsolated { self?.guarded(e) ?? true } ? e : nil
            }
        }

        private func guarded(_ e: NSEvent) -> Bool {
            guard !forwarding, let w = window, e.window === w, Self.steals(focus: w.firstResponder, inside: inner, shield: self) else { return true }
            w.makeFirstResponder(self)
            if e.modifierFlags.contains(.command) { return true }   // команды программы идут своим путём
            keyDown(with: e)
            return false
        }

        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.contains(.command) { return super.keyDown(with: event) }
            guard Self.scrolls(event.keyCode), !forwarding else { return }
            forwarding = true
            defer { forwarding = false }
            inner.keyDown(with: event)
        }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .image }
        override func accessibilityLabel() -> String? { String(localized: "Просмотр файла. Ссылки внутри не открываются") }
        override func accessibilityChildren() -> [Any]? { [] }
    }
}

struct DocPDFView: NSViewRepresentable {
    let url: URL

    @MainActor final class Links: NSObject, @preconcurrency PDFViewDelegate {
        /// Ссылка из файла открылась бы в другом браузере, с настоящего адреса человека: Kaban её только называет.
        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            Toast.show(verbatim: String(localized: "Ссылки из документов Kaban не открывает: \(url.absoluteString.prefix(200).description)"), in: sender.window)
        }
    }

    func makeCoordinator() -> Links { Links() }
    /// Меню и службы системы над выделенным текстом («Искать в Google», «Перевести», «Найти в словаре») увели бы его
    /// наружу мимо прокси, а поиск открыл бы другой браузер. Остаются «Скопировать», масштаб и листание.
    final class Page: PDFView {
        override func menu(for event: NSEvent) -> NSMenu? {
            guard let menu = super.menu(for: event) else { return nil }
            NoteMenuPolicy.clean(menu)
            return menu.items.isEmpty ? nil : menu
        }
        override func quickLook(with event: NSEvent) {}
        override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? { nil }
    }

    func makeNSView(context: Context) -> PDFView {
        let v = Page()
        v.autoScales = true
        v.delegate = context.coordinator
        v.document = PDFDocument(url: url)
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {
        if v.document?.documentURL != url { v.document = PDFDocument(url: url) }
    }
}
