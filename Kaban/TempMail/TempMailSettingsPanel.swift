// Настройки раздела «Временная почта»: честная строка о том, где лежат письма, ключ переноса и «Удалить всё и забыть меня».
import SwiftUI

struct TempMailSettingsPanel: View {
    @ObservedObject var model: TempMailModel
    @State private var shownKey: String?
    @State private var entered = ""
    @State private var asking = false
    @State private var working = false

    /// Честно о том, чем временный адрес отличается от своего ящика.
    static var honest: String {
        String(localized: "Письма временных адресов лежат на нашем сервере до 30 дней. Сайты могут заблокировать такой адрес — не заводите на него важные аккаунты.")
    }

    /// Честно о пути запросов: временная почта не идёт через прокси профилей.
    static var network: String {
        String(localized: "Запросы временной почты идут с вашего адреса сети, не через прокси профилей. Сайты этого не видят; видит только наш сервер.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Временная почта").font(.headline)
            Text(verbatim: Self.honest).settingNote()
            Text(verbatim: Self.network).settingNote()
            Text("Заметки и привязка к профилю остаются на этом Mac. На сервер уходят только ключ установки, домен и желаемое имя адреса. Сервер видит, что ваши адреса принадлежат одной установке.")
                .settingNote()
            if model.service == .notStarted, model.addresses.isEmpty {
                Text("Сервис ещё не запущен.").settingNote()
            } else {
                Divider()
                keyRows
                Divider()
                SettingRow("Удалить всё и забыть меня", "Сервер сотрёт ваши адреса и письма, Kaban — файлы на этом Mac и ключ. Имена адресов больше никому не выдадут. Вернуть нельзя.") {
                    Button("Удалить всё", role: .destructive) { asking = true }.disabled(working || !model.hasKey)
                }
            }
            TempMailNoticeBar(model: model)
        }
        .padding(16)
        .frame(width: 440)
        .confirmationDialog("Удалить все временные адреса и письма?", isPresented: $asking) {
            Button("Удалить всё и забыть меня", role: .destructive) {
                working = true
                Task { await model.forgetMe(); (working, shownKey) = (false, nil) }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Аккаунты, заведённые на эти адреса, останутся без почты. Вернуть нельзя.")
        }
    }

    @ViewBuilder private var keyRows: some View {
        SettingRow("Ключ переноса", "По этому ключу сервер узнаёт вашу установку. Без него адреса не перенести на другой Mac. Не показывайте ключ никому: с ним читают ваши письма.") {
            Button("Показать ключ переноса") { Task { shownKey = await model.transferKey() } }.disabled(!model.hasKey)
        }
        if let key = shownKey {
            HStack(spacing: 8) {
                Text(verbatim: key).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Скопировать") { model.copyCode(key) }.controlSize(.small)
                Button("Скрыть") { shownKey = nil }.controlSize(.small)
            }
        }
        if model.addresses.isEmpty {
            DisclosureRow("Перенести адреса с другого Mac") {
                HStack(spacing: 8) {
                    SecureField("Ключ переноса", text: $entered).textFieldStyle(.roundedBorder)
                    Button("Перенести") {
                        working = true
                        Task { if await model.adoptKey(entered) { entered = "" }; working = false }
                    }
                    .disabled(working || entered.isEmpty)
                }
            }
        }
    }
}
