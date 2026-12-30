// Почта, экран (ML5): встроенная инструкция «Как получить пароль приложения» для Gmail и Яндекса.
// Страницы настроек открываются в окне привязанного профиля (через его прокси), а не в системном браузере.
import SwiftUI

struct MailGuidePage: Identifiable, Hashable {
    let id: String
    let title: String
    let url: URL
}

enum MailGuide {
    static let googleAppPasswords = URL(string: "https://myaccount.google.com/apppasswords")!
    static let yandexAppPasswords = URL(string: "https://id.yandex.ru/security/app-passwords")!
    static let yandexMailSetup = URL(string: "https://mail.yandex.ru/#setup/client")!

    static func has(_ service: MailService) -> Bool { service == .gmail || service == .yandex }

    /// Шаги текстом, по порядку.
    static func steps(_ service: MailService) -> [String] {
        switch service {
        case .gmail: [
            String(localized: "Включите двухэтапную проверку в аккаунте Google: без неё паролей приложений нет."),
            String(localized: "Откройте страницу «Пароли приложений» кнопкой ниже и войдите в аккаунт."),
            String(localized: "Введите любое название, например Kaban, и нажмите «Создать»."),
            String(localized: "Скопируйте пароль из 16 букв и вставьте его в поле «Пароль» выше. Пробелы Kaban уберёт сам."),
            String(localized: "Обычный пароль от аккаунта Google не подойдёт: почтовым программам Google его не принимает."),
        ]
        case .yandex: [
            String(localized: "Включите доступ почтовых программ: откройте настройки почты Яндекса кнопкой ниже, раздел «Почтовые программы», и отметьте «С сервера imap.yandex.ru по протоколу IMAP» и «Пароли приложений»."),
            String(localized: "Откройте страницу «Пароли приложений» кнопкой ниже."),
            String(localized: "Нажмите «Создать пароль приложения», выберите «Почта» и дайте название, например Kaban."),
            String(localized: "Скопируйте пароль и вставьте его в поле «Пароль» выше."),
            String(localized: "Обычный пароль от Яндекса не подойдёт: почтовым программам нужен пароль приложения."),
        ]
        case .other: []
        }
    }

    static func pages(_ service: MailService) -> [MailGuidePage] {
        switch service {
        case .gmail: [MailGuidePage(id: "google", title: String(localized: "Пароли приложений"), url: googleAppPasswords)]
        case .yandex: [
            MailGuidePage(id: "yandex-setup", title: String(localized: "Настройки почты"), url: yandexMailSetup),
            MailGuidePage(id: "yandex", title: String(localized: "Пароли приложений"), url: yandexAppPasswords),
        ]
        case .other: []
        }
    }
}

/// Инструкция под полем пароля: раскрыта сразу, шаги с номерами, кнопки «Открыть … в профиле».
struct MailGuideView: View {
    let service: MailService
    /// Имя привязанного профиля; nil — профиль не выбран: кнопка спросит, в каком открыть.
    let profile: String?
    let open: (URL) -> Void
    @Binding var isOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DisclosureRow("Как получить пароль приложения", isExpanded: $isOpen) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(MailGuide.steps(service).enumerated()), id: \.offset) { n, step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: "\(n + 1).").monospacedDigit().foregroundStyle(.secondary).frame(width: 18, alignment: .trailing)
                            Text(verbatim: step).fixedSize(horizontal: false, vertical: true).lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(MailGuide.pages(service)) { page in
                            Button(profile.map { MailWords.guideOpen(page.title, profile: $0) } ?? MailWords.guideOpenAsk(page.title)) { open(page.url) }
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, 24).padding(.top, 2)
                    Text(verbatim: profile == nil ? MailWords.guideNoteAsk : MailWords.guideNote).font(.caption).foregroundStyle(.secondary)
                        .summaryLineText().padding(.leading, 24)
                }
                .font(.callout)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .quaternaryLabelColor).opacity(0.35)))
    }
}
