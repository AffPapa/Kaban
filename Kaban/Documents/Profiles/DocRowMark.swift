import AppKit
import SwiftUI

/// Точка цвета профиля у номера строки: по ней видно связь, по ней же профиль открывается мышью.
@MainActor
enum DocRowMark {
    /// Сколько места точка занимает слева от номера.
    static let width: CGFloat = 18

    static func rect(in row: NSRect) -> NSRect { NSRect(x: row.minX + 6, y: (row.midY - 5).rounded(), width: 9, height: 9) }

    static func draw(_ state: DocRowProfile, in row: NSRect) {
        let r = rect(in: row)
        switch state {
        case .active(let p):
            ProfileColorPalette.color(p.color).setFill()
            NSBezierPath(ovalIn: r).fill()
        case .archived, .gone:
            // Пустой кружок — архив, перечёркнутый — профиля больше нет.
            NSColor.secondaryLabelColor.setStroke()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 1.5
            ring.stroke()
            guard case .gone = state else { return }
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: r.minX, y: r.maxY)); slash.line(to: NSPoint(x: r.maxX, y: r.minY))
            slash.lineWidth = 1.5
            slash.stroke()
        }
    }

    /// Значок живого столбца в его заголовке.
    static func drawLive(in box: NSRect) {
        guard box.width >= 44, let base = NSImage(systemSymbolName: "link", accessibilityDescription: nil),
              let image = base.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold).applying(.init(paletteColors: [.controlAccentColor]))) else { return }
        let s = image.size
        image.draw(in: NSRect(x: box.maxX - s.width - 6, y: (box.midY - s.height / 2).rounded(), width: s.width, height: s.height), from: .zero,
                   operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// Профиль выбранной строки внизу таблицы: имя и «открыть» одним нажатием — и с клавиатуры, и для VoiceOver.
struct DocRowProfileButton: View {
    @ObservedObject var controller: DocSheetController

    var body: some View {
        if let id = controller.activeLink, case .active(let p) = DocRowProfile(id) {
            Button { controller.openProfiles([controller.selection.active.row]) } label: {
                HStack(spacing: 5) {
                    Circle().fill(Color(nsColor: ProfileColorPalette.color(p.color))).frame(width: 8, height: 8)
                    Text(verbatim: p.name).font(.system(size: 12)).lineLimit(1).frame(maxWidth: 180).fixedSize(horizontal: true, vertical: false)
                }
            }
            .buttonStyle(.hitLink)
            .help("Открыть профиль «\(p.name)»").accessibilityLabel("Открыть профиль «\(p.name)»")
        }
    }
}
