// Показ тела письма временного адреса: простой текст. Вход — `MailParsed`.
// Временный вид: при слиянии ведущий заменит его общим показом письма из «Почты» (`MailMessageView`, задание ML5).
// HTML здесь не рисуется: текст берётся из текстовой части, а если её нет — вынимается из HTML (`MailHtmlSafe.text`).
import SwiftUI

struct TempMailBody: View {
    let parsed: MailParsed

    static func text(_ parsed: MailParsed) -> String {
        if let t = parsed.text, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return t }
        return parsed.html.map(MailHtmlSafe.text(fromHTML:)) ?? ""
    }

    var body: some View {
        let text = Self.text(parsed)
        ScrollView {
            Group {
                if text.isEmpty {
                    Text("В письме нет текста.").foregroundStyle(.secondary)
                } else {
                    Text(verbatim: text).textSelection(.enabled)
                }
            }
            .font(.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
    }
}
