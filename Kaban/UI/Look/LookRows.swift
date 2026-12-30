import SwiftUI

/// Строка «Тема» для вкладки настроек «Вид».
struct ThemeRow: View {
    @ObservedObject private var live = SettingsLive.shared

    var body: some View {
        // Пояснение — на всю ширину под названием и меню, как у остальных строк (`SettingRow`), а не столбиком слева от меню.
        SettingRow("Тема Kaban", "Меняются окна Kaban и его страницы. Сайты по-прежнему видят тему macOS: иначе смена темы выдала бы, что профили открыты в одной программе.") {
            Picker("Тема Kaban", selection: live.binding({ AppTheme.current }, { AppTheme.current = $0 })) {
                ForEach(AppTheme.allCases) { Text(verbatim: $0.title).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
    }
}

/// Строки «Окно браузера» для вкладки настроек «Вид»: панель инструментов, панель избранного, новая вкладка.
struct BrowserLookRows: View {
    @ObservedObject private var live = SettingsLive.shared
    @State private var choosing = false

    var body: some View {
        SettingRow("Панель инструментов", BrowserLook.frontWindow == nil ? "Откроется окно профиля: кнопки переставляют прямо в нём." : "Какие кнопки видны и в каком порядке — во всех окнах сразу.") {
            Button("Настроить…") { BrowserLook.customizeToolbar() }
                .accessibilityLabel("Настроить панель инструментов…")
        }
        Toggle("Показывать панель избранного", isOn: live.binding({ BrowserApp.shared.settings.showBookmarksBar }, { BrowserLook.setBookmarksBar($0) }))
        Toggle("Показывать панель сайтов", isOn: live.binding({ SidePanelStrip.isShown }, { SidePanelStrip.isShown = $0 }))
            .help("Полоса значков у правого края окна профиля: Telegram, мессенджеры и сайты в колонке рядом со страницей")
        Toggle("Показывать панель сайтов в пульте", isOn: live.binding({ PultSidePanel.isShown }, { PultSidePanel.isShown = $0 }))
            .help("Полоса значков у правого края пульта: те же общие страницы, что в окнах профилей, одна страница — одно место (⌃⌘S при пульте впереди)")
        LabeledContent("Новая вкладка") {
            HStack(spacing: 8) {
                Picker("Новая вкладка", selection: live.binding({ StartPageLayout.current.blank }, { StartPageLayout.current.blank = $0 })) {
                    Text("Избранное и частые сайты").tag(false)
                    Text("Пустая страница").tag(true)
                }
                .labelsHidden().fixedSize()
                if !StartPageLayout.current.blank {
                    Button("Блоки…") { choosing = true }.popover(isPresented: $choosing, arrowEdge: .bottom) { blocks }
                        .accessibilityLabel("Блоки новой вкладки")
                }
            }
        }
    }

    private var blocks: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(StartPageBlock.allCases) { b in
                Toggle(isOn: live.binding({ StartPageLayout.current.shows(b) }, { StartPageLayout.current.set(b, shown: $0) })) { Text(verbatim: b.title) }
            }
        }
        .toggleStyle(.checkbox).padding(16).fixedSize()
    }
}
