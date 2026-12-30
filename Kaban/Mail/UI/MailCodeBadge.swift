// Почта и «Временная почта»: крупная плашка одноразового кода в открытом письме — код читается с одного взгляда,
// рядом заметная кнопка «Скопировать». Сам код находит `MailCodeFinder`; копирование — действие, которое даёт экран
// (у обоих разделов буфер подменяемый: `MailDeps.copy`, `TempMailDeps.copy`).
import SwiftUI

enum MailCodeShow {
    /// Код для показа: шесть цифр — «482 913», восемь — «1234 5678»; остальное как есть. В буфер всегда идёт код без пробелов.
    static func spaced(_ code: String) -> String {
        guard code.count == 6 || code.count == 8, code.allSatisfy(\.isNumber) else { return code }
        let half = code.index(code.startIndex, offsetBy: code.count / 2)
        return code[..<half] + "\u{202F}" + code[half...]
    }
}

struct MailCodeBadge: View {
    let code: String
    /// Экран уже отметил «скопировано» сам (клавиша C, нажатие в списке).
    var copiedOutside = false
    let copy: () -> Void
    @State private var copiedHere = false

    private var copied: Bool { copiedHere || copiedOutside }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: MailWords.codeTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(verbatim: MailCodeShow.spaced(code))
                    .font(.system(size: 26, weight: .semibold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.6)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(MailWords.codeIs(code))
            Spacer(minLength: 8)
            Button {
                copy()
                copiedHere = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copiedHere = false }
            } label: {
                Label(copied ? MailWords.copied : MailWords.copy, systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderedProminent).controlSize(.large).fixedSize()
            .help(MailWords.copyCodeHelp)
            .accessibilityLabel(MailWords.copyCode(code))
        }
    }
}
