// Раздел пульта «Временная почта»: «+ Адрес» — в строке окна (`PaneTop`, G6); в разделе сверху домен, имя и заметка
// нового адреса и настройки раздела, слева адреса, справа письма.
// Части экрана — в `TempMailViews.swift`, показ тела письма — `TempMailBody.swift`, настройки раздела — `TempMailSettingsPanel.swift`.
import SwiftUI

struct TempMailPane: View {
    @ObservedObject var model: TempMailModel
    @State private var settings = false

    init(model: TempMailModel = .shared) { self.model = model }

    var body: some View {
        Group {
            if model.isLocked {
                Color.clear   // запертый Kaban ничего не показывает
            } else if !model.addresses.isEmpty || model.undoable != nil {
                full
            } else {
                switch model.service {
                case .notStarted: TempMailNotStarted()
                case .offline: TempMailOffline(model: model)
                case .unknown, .ready: empty
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) { if !model.isLocked, model.addresses.isEmpty, model.undoable == nil { settingsButton.padding(12) } }
        .onAppear { model.sectionOpened() }
        .onDisappear { model.sectionClosed() }
        .paneTop(.tempMail, Self.top(model))
    }

    /// Что раздел кладёт в строку окна: «+ Адрес» (с доменом, именем и заметкой, выбранными в разделе). Запертый Kaban —
    /// ничего; служба не настроена или недоступна — получать адрес нечем. Настройки раздела остались в разделе: отдельная
    /// кнопка в строке окна — ещё один элемент, а каждый стоит 20–40 мс при входе (замер G6).
    static func top(_ m: TempMailModel) -> PaneTop {
        guard !m.isLocked else { return .none }
        let can = !m.addresses.isEmpty || m.undoable != nil || m.service == .unknown || m.service == .ready
        guard can else { return .none }
        return PaneTop(create: .button(String(localized: "Адрес"), help: String(localized: "Получить адрес с доменом, именем и заметкой, выбранными в разделе"), enabled: !m.busy) {
            Task { await m.getAddress() }
        })
    }

    private var settingsButton: some View {
        Button { settings = true } label: { Image(systemName: "slider.horizontal.3") }
            .buttonStyle(.hitBorderless)
            .help("Настройки раздела")
            .accessibilityLabel("Настройки раздела")
            .popover(isPresented: $settings, arrowEdge: .bottom) { TempMailSettingsPanel(model: model) }
    }

    private var getButton: some View {
        Button("Получить адрес") { Task { await model.getAddress() } }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.busy)
    }

    /// Мелкая строка у кнопки «Получить адрес»: откуда идут запросы раздела.
    private var networkNote: some View {
        Text(verbatim: TempMailSettingsPanel.network).font(.caption).foregroundStyle(.secondary).summaryLineText()
    }

    /// Выбранному домену осталось меньше 90 дней: адрес проживёт только до конца его оплаты.
    @ViewBuilder private var domainNote: some View {
        if let text = model.shortDomainNote {
            Text(verbatim: text).font(.caption).foregroundStyle(.orange).summaryLineText()
        }
    }

    /// Адресов ещё нет: всё нужное для первого адреса — в середине экрана.
    private var empty: some View {
        EmptyPane("Временных адресов пока нет", ControlPane.tempMail.systemImage,
                  "Адрес закрепляется за вами на три месяца — для регистраций и кодов подтверждения. К адресу можно оставить заметку, для чего он.") {
            VStack(spacing: 10) {
                TempMailForm(model: model, stacked: true)
                getButton
                domainNote.multilineTextAlignment(.center)
                networkNote.multilineTextAlignment(.center)
                TempMailNoticeBar(model: model)
            }
            .frame(maxWidth: 420)
        }
    }

    private var full: some View {
        VStack(spacing: 0) {
            // Поля нового адреса; сама кнопка «+ Адрес» — в строке окна.
            HStack(spacing: 10) {
                Text("Новый адрес:").foregroundStyle(.secondary).lineLimit(1).fixedSize()
                TempMailForm(model: model, stacked: false)
                Spacer(minLength: 0)
                settingsButton
            }
            .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 4)
            domainNote.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 2)
            networkNote.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 8)
            TempMailNoticeBar(model: model).padding(.horizontal, 16)
            Divider()
            HStack(spacing: 0) {
                TempMailAddressList(model: model).frame(width: 340)
                Divider()
                TempMailMessages(model: model)
            }
        }
    }
}
