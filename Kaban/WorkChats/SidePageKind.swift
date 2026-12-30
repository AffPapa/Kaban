// Чья страница панели сайтов: слова о принадлежности и строка в шапке колонки общей страницы.
// Общая страница — один отдельный вход на все окна, со своим путём в сеть; страница профиля — вход и сеть профиля.
import SwiftUI

/// Слова о том, чей у страницы вход и чья сеть: лист добавления, шапка колонки, подсказка значка, меню.
@MainActor
enum SidePageKindWords {
    static var shared: String { String(localized: "Общая страница · отдельный вход") }
    /// То же, когда колонке тесно.
    static var sharedShort: String { String(localized: "Отдельный вход") }
    static var sharedTip: String { String(localized: "Общая страница панели: один отдельный вход на все окна. Куки и путь в сеть у неё свои, не профиля.") }

    /// Под выбором «Для всех окон» в листе добавления. В частном окне — ещё и о том, что вход сохраняется.
    static func sharedNote(private isPrivate: Bool) -> String {
        isPrivate ? String(localized: "Один отдельный вход, доступный из всех окон. Он сохраняется и в частном окне.")
                  : String(localized: "Один отдельный вход, доступный из всех окон. Куки и путь в сеть — свои, не профиля.")
    }
    static var ownNote: String { String(localized: "Вход, прокси и защита этого профиля; в других окнах её нет.") }

    /// Подсказка значка общей страницы.
    static func tip(_ c: WorkChat) -> String { String(localized: "\(c.title) — общая страница, отдельный вход") }

    /// Пункт меню общей страницы: открывается не она сама, а её адрес — с входом и сетью профиля.
    static var openInTab: String { String(localized: "Открыть во вкладке профиля — с его входом и сетью") }
    static var openInTabTip: String { String(localized: "Адрес страницы откроется обычной вкладкой: с куками и прокси профиля, а не панели. Вход общей страницы туда не переносится.") }

    /// Отметка в частном окне: общая страница — не его вкладка.
    static var keepsSignIn: String { String(localized: "Не частная: вход сохраняется") }
    static var keepsSignInTip: String { String(localized: "Частное окно ничего не запоминает о своих вкладках. Общая страница панели — не вкладка этого окна: у неё свой отдельный вход, и он сохраняется, как обычно.") }
}

/// Постоянная строка под названием общей страницы: «Общая страница · отдельный вход · <путь в сеть>».
/// Путь — кнопка: ведёт в вопрос «Путь в сеть». Telegram до входа — ещё и «Через прокси…», как раньше.
struct SidePageKindLine: View {
    let model: WorkChatsModel
    let chat: WorkChat
    let ask: (WorkChatDialog) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: chat.path == .direct ? "globe" : "network").foregroundStyle(.secondary).accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {   // узко: «Отдельный вход» вместо обрезанных слов
                row(SidePageKindWords.shared)
                row(SidePageKindWords.sharedShort)
            }
            Spacer(minLength: 0)
        }
        .help(SidePageKindWords.sharedTip + " " + WorkChatWords.path(chat))
    }

    private func row(_ kind: String) -> some View {
        let fresh = chat.isTelegram && chat.path == .direct && !model.isSignedIn(chat)
        return HStack(spacing: 4) {
            Text(verbatim: kind + " ·").foregroundStyle(.secondary).lineLimit(1).fixedSize()
            Button { ask(.path(chat.id)) } label: { Text(verbatim: WorkChatWords.path(chat, short: true)).lineLimit(1) }
                .buttonStyle(.hitPlain).accessibilityLabel(WorkChatWords.path(chat))
            if fresh { Button("Через прокси…") { ask(.path(chat.id)) }.buttonStyle(.hitLink).fixedSize() }
        }
    }
}

/// Отметка в частном окне под строкой общей страницы: вход этой страницы сохраняется, как обычно.
struct SidePagePrivateMark: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "eye").foregroundStyle(.orange).accessibilityHidden(true)
            Text(verbatim: SidePageKindWords.keepsSignIn).lineLimit(1)
            Spacer(minLength: 0)
        }
        .help(SidePageKindWords.keepsSignInTip)
    }
}

/// Малые кнопки в шапке колонки: «Назад», «Вперёд», «Обновить» — то же, что ⌘[, ⌘] и ⌘R при клавиатуре в странице.
/// `tab` — страница, если она стоит в этой колонке; «Обновить» спящую или не открытую страницу открывает.
struct SidePageNavButtons: View {
    let tab: BrowserTab?
    let canReload: Bool
    let reload: () -> Void

    var body: some View {
        // Раз в секунду: «можно назад» меняется и без загрузки (страница сама пишет в свою историю), а модель об этом молчит.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let live = tab.flatMap { $0.isHibernated || $0.isClosed ? nil : $0 }
            HStack(spacing: 6) {
                Button { live?.goBack() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.hitBorderless).disabled(live?.canGoBack != true).help("Назад").accessibilityLabel("Назад")
                Button { live?.goForward() } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.hitBorderless).disabled(live?.canGoForward != true).help("Вперёд").accessibilityLabel("Вперёд")
                Button(action: reload) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.hitBorderless).disabled(!canReload).help("Обновить").accessibilityLabel("Обновить")
            }
        }
        .fixedSize()
    }
}
