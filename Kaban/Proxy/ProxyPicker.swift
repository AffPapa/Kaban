import SwiftUI

/// Выбор прокси в карточке профиля. Новый прокси добавляется прямо здесь, во всплывающем окне, — карточка не закрывается.
struct ProxyPicker: View {
    @Binding var selection: UUID?
    @ObservedObject private var proxiesModel = ProxiesWindow.model
    @State private var adding = false

    var body: some View {
        let _ = proxiesModel.tick
        let app = BrowserApp.shared
        let users = ProxyUsage.counts()
        let shown = ProxyPickMenu.shown(app.proxies.proxies, users: users, keep: selection)
        Picker(ProxyWords.single, selection: $selection) {
            Text("Без прокси (прямое подключение)").tag(UUID?.none)
            ForEach(shown) { p in Text(verbatim: ProxyMenuTitle.title(p, users: users[p.id] ?? 0)).tag(Optional(p.id)) }
        }
        if let r = app.proxies.proxy(selection) {
            HStack(spacing: 6) {
                if proxiesModel.spins(r) { ProgressView().controlSize(.small) }
                else { Circle().fill(r.lastStatus == "ok" ? Color.green : r.lastStatus == "fail" ? .red : .gray.opacity(0.4)).frame(width: 8, height: 8) }
                Text(status(r)).font(.caption).foregroundStyle(r.lastStatus == "fail" ? Color.red : Color.secondary).lineLimit(1)
                Spacer()
                Button("Проверить") { proxiesModel.check([r.id]) }.controlSize(.small).disabled(proxiesModel.checking.contains(r.id))
            }
        }
        if let r = app.proxies.proxy(selection), let advice = r.advice {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(advice).font(.caption).foregroundStyle(.secondary).summaryLineText()
                Spacer(minLength: 0)
                Button(ProxyTrouble.copyTitle) { ProxyTrouble.copyReport(r.id) }.controlSize(.small).fixedSize()
            }
        }
        HStack {
            Button { adding = true } label: { Label("Добавить прокси…", systemImage: "plus") }
                .popover(isPresented: $adding, arrowEdge: .bottom) {
                    ProxyQuickAddPopover(selection: $selection) { adding = false }
                }
            Spacer()
            if shown.count < app.proxies.proxies.count {
                Button { ProxyPickMenu.popUp(users: users) { selection = $0 } } label: { Text(verbatim: ProxyPickMenu.title) }
            }
            Button("Открыть «Прокси»") { ProxiesWindow.show() }.buttonStyle(.hitLink)
        }
    }

    private func status(_ r: ProxyRecord) -> String {
        switch r.lastStatus {
        case "ok":
            let place = [r.countryName, r.lastCity].filter { !$0.isEmpty }.joined(separator: ", ")
            return [r.lastIP, place, r.latencyText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case "fail": return r.lastError.isEmpty ? String(localized: "Не отвечает") : r.lastError
        default: return String(localized: "Ещё не проверен")
        }
    }
}
