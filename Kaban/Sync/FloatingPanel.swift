import AppKit
import SwiftUI

/// Плавающая панель поверх окон всех программ, место которой помнится. Из неё сделаны панели синхронизатора и сценариев
/// и окно «Свой текст».
@MainActor
enum FloatingPanel {
    enum Corner { case topRight, bottomRight }

    /// `corner` — где встать в первый раз: рядом с этим углом главного экрана (nil — посередине).
    static func make(_ title: String, _ view: some View, size: NSSize, style: NSWindow.StyleMask, name: String, corner: Corner?) -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: style.union([.titled, .utilityWindow, .nonactivatingPanel]),
                        backing: .buffered, defer: false)
        p.identifier = NSUserInterfaceItemIdentifier(name)
        p.title = title
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let hc = NSHostingController(rootView: view)
        if style.contains(.hudWindow) {   // маленькая панель: размер — по содержимому, поля ввода не отбирают клавиши у страницы
            p.becomesKeyOnlyIfNeeded = true
            p.isMovableByWindowBackground = true
            hc.sizingOptions = [.preferredContentSize]
        }
        p.contentViewController = hc
        if !style.contains(.hudWindow) { p.setContentSize(size) }
        if !p.setFrameUsingName(name) {
            if let corner, let s = NSScreen.main?.visibleFrame {
                p.setFrameOrigin(NSPoint(x: s.maxX - p.frame.width - 20, y: corner == .topRight ? s.maxY - p.frame.height - 20 : s.minY + 20))
            } else { p.center() }
        }
        p.setFrameAutosaveName(name)
        return p
    }
}
