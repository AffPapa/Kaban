import SwiftUI

/// «Дополнительная защита» в окошке щита: строгий режим движка и сигнал «не продавать мои данные» для этого сайта.
/// Раздел свёрнут, пока ничего не включено; нет таких настроек в этой macOS — раздела нет вовсе.
struct StrictSiteRows: View {
    let ref: ProfileRef
    let host: String
    let tab: BrowserTab
    @State private var open: Bool
    @State private var strict: Bool
    @State private var signal: Bool

    init(ref: ProfileRef, host: String, tab: BrowserTab) {
        self.ref = ref; self.host = host; self.tab = tab
        let s = StrictSite.isOn(ref, host: host), g = StrictSite.isSignalOn(ref, host: host)
        _strict = State(initialValue: s)
        _signal = State(initialValue: g)
        _open = State(initialValue: s || g)
    }

    var body: some View {
        if StrictSite.isAvailable {
            DisclosureRow("Дополнительная защита", isExpanded: $open) {
                line("Строгий режим",
                     "Для сайтов, которым вы не доверяете. Выключает звонки, камеру, 3D-графику и фоновые службы. Мессенджеры и сложные сайты в нём не работают, а сам режим сайту заметен.",
                     isOn: $strict)
                    .onChange(of: strict) { _, v in
                        StrictSite.setOn(ref, host: host, v)
                        UnsentTextGuard.reload(tab)   // с набранным текстом — сначала вопрос
                    }
                if StrictSite.isSignalAvailable {
                    line("Просить не продавать мои данные",
                         "Сайт получит такую просьбу с каждым запросом. Её шлют немногие, поэтому профиль станет чуть заметнее.",
                         isOn: $signal)
                        .onChange(of: signal) { _, v in
                            StrictSite.setSignalOn(ref, host: host, v)
                            UnsentTextGuard.reload(tab)   // с набранным текстом — сначала вопрос
                        }
                }
            }
        }
    }

    private func line(_ title: LocalizedStringKey, _ note: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(title, isOn: isOn)
            Text(note).note()
        }
    }
}
