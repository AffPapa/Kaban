import Foundation

/// Почта: стык разбора письма (`MimeMessage`) с общим договором (`MailParsed`) — то, что экран получает для показа.
extension MimeMessage {
    /// Разобранное письмо в виде общего договора. `html` — как пришёл: показывать только через `safeHtml()`.
    func parsed() -> MailParsed {
        MailParsed(from: from, to: to, subject: subject, date: date, text: plainText, html: html,
                   attachments: attachments.filter { !$0.isInline }.map {
                       MailAttachment(part: $0.path.map(String.init).joined(separator: "."), name: $0.name, size: $0.size, mimeType: $0.mimeType)
                   },
                   inlineImages: inlineImages.map { MailInlineImage(contentID: $0.key, mimeType: $0.value.mimeType, data: $0.value.data) }
                       .sorted { $0.contentID < $1.contentID },
                   found: found(), isFallback: html == nil && attachments.isEmpty && root.children.isEmpty && from == nil)
    }

    /// Байты вложения по записи общего договора (поле `part` — путь от корня через точку).
    func data(of attachment: MailAttachment) -> Data? {
        let path = attachment.part.split(separator: ".").compactMap { Int($0) }
        return attachments.first { $0.path == path }.flatMap { data(of: $0) }
    }
}
