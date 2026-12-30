import AppKit
import SwiftUI

/// Поля профиля по вкладкам — общие для карточки справа и полной формы «Новый профиль».
/// Две вкладки: «Основное» и «Защита» (прокси, утечки, отпечаток — как меня видит сайт).
/// На виду — частое; редкое свёрнуто в «Дополнительно».
struct ProfileFormBody: View {
    @Binding var profile: Profile
    @Binding var tagsText: String
    @Binding var tab: Int
    let compact: Bool
    var nameFocused: FocusState<Bool>.Binding
    @State private var customStatus = false
    @State private var newStage = ""
    @State private var moreBasics = false
    private static let customStatusTag = "\u{1}custom"

    /// Номера вкладок.
    enum Tab { static let basics = 0, protection = 1 }

    var body: some View {
        VStack(spacing: 0) {
            tabs
                .padding(.horizontal, compact ? 10 : 16).padding(.vertical, compact ? 8 : 16)
            Form {
                if tab == Tab.protection { protection } else { basics }
            }
            .formStyle(.grouped)
        }
    }

    private var tabs: some View {
        Picker("Раздел", selection: $tab) {
            Text("Основное").tag(Tab.basics)
            Text("Защита").tag(Tab.protection)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(compact ? .small : .regular)
        .fixedSize()
    }

    @ViewBuilder private var basics: some View {
        TextField("Название", text: $profile.name).focused(nameFocused)
        LabeledContent("Значок и цвет") { ProfileBadgePicker(icon: $profile.icon, color: $profile.color) }
        groupPicker($profile.groupID)
        TextField("Теги", text: $tagsText, prompt: Text("через запятую"))
        Picker("Этап", selection: statusChoice) {
            Text("Без этапа").tag("")
            ForEach(ProfileStages.all) { Text($0.title).tag($0.title) }
            Divider()
            Text("Новый этап…").tag(Self.customStatusTag)
        }
        if customStatus {
            // Пишется по Вводу, а не по буквам: каждая промежуточная строка стала бы этапом.
            TextField("Новый этап", text: $newStage, prompt: Text("например: на проверке")).onSubmit {
                let n = ProfileStore.stageName(newStage)
                if !n.isEmpty { profile.status = n }
                newStage = ""; customStatus = false
            }
        }
        TextField("Заметка", text: $profile.note, prompt: Text("необязательно"), axis: .vertical).lineLimit(3...10)
        Section {
            DisclosureRow("Дополнительно", isExpanded: $moreBasics) {
                TextField("Стартовая страница", text: $profile.startURL, prompt: Text("пусто — стартовая Kaban"))
                ProfileSitesRow(profileID: profile.id).id(profile.id)   // закреплённые сайты и стартовый набор
                // Общие закладки видны всем профилям (пульт → «Закладки» → «Общие»); отметка работает, когда это выключено.
                Toggle("Показывать в этом профиле общие закладки", isOn: SharedBookmarks.everywhere ? .constant(true) : $profile.sharedBookmarks)
                    .disabled(SharedBookmarks.everywhere)
                    .help(SharedBookmarks.everywhere ? "Общие закладки сейчас видны во всех профилях. Выключается в пульте: «Закладки и история» → «Общие» → меню «Ещё»." : "")
            }
        }
        if BrowserApp.shared.profiles.profile(profile.id) != nil { ProfileHistorySection(profileID: profile.id).id(profile.id) }
    }

    private var statusChoice: Binding<String> {
        Binding(get: { customStatus ? Self.customStatusTag : ProfileStages.display(profile.status) }, set: { v in
            customStatus = v == Self.customStatusTag
            if !customStatus { profile.status = v }
        })
    }

    /// Выбор прокси в форме. «Без прокси» выбрал сам человек — прямой выход разрешён: иначе после «прокси → без прокси»
    /// режим остался бы «только через прокси», и новый профиль не открыл бы ни одной страницы.
    private var proxyChoice: Binding<UUID?> {
        Binding(get: { profile.proxyID }, set: { Self.choose(proxy: $0, in: &profile) })
    }

    static func choose(proxy: UUID?, in profile: inout Profile) {
        profile.proxyID = proxy
        if proxy == nil { profile.netMode = .direct }
    }

    /// «Защита» = бывшие «Прокси и защита» + «Отпечаток»: прокси одним полем, утечки и отпечаток — строками состояния.
    @ViewBuilder private var protection: some View {
        Section {
            ProxyPicker(selection: proxyChoice)
            // Прокси уже стоит у другого профиля — предупреждение и «Взять свободный» (`ProxyShare`).
            ProxyShareLine(profileID: profile.id, selection: $profile.proxyID)
            TrafficSaverToggle(profileID: profile.id)   // «Не загружать картинки и видео»
            DirectSitesRow(profileID: profile.id)   // сайты мимо прокси, если такие есть
        } footer: {
            Text("Если прокси не отвечает, страницы не откроются — напрямую профиль не ходит.").font(.caption)
        }
        FingerprintEditor(profile: $profile)
    }
}

/// Значок и цвет профиля — один элемент: кружок со значком, по щелчку — эмодзи и цвета (как у списков в «Напоминаниях»).
struct ProfileBadgePicker: View {
    @Binding var icon: String
    @Binding var color: ProfileColor
    @State private var open = false
    @FocusState private var iconFocused: Bool

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 6) {
                ZStack {
                    Circle().fill(Color(nsColor: ProfileColorPalette.color(color)).opacity(0.28))
                    Text(icon.isEmpty ? "🐗" : icon).font(.system(size: 15))
                }
                .frame(width: 26, height: 26)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Значок и цвет: \(icon), \(color.title)"))
        .help("Значок и цвет профиля")
        .popover(isPresented: $open, arrowEdge: .bottom) { popover }
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Значок", text: iconBinding)
                    .labelsHidden()
                    .focused($iconFocused)
                    .multilineTextAlignment(.center)
                    .frame(width: 44)
                Button("Выбрать эмодзи…") {
                    iconFocused = true
                    DispatchQueue.main.async { NSApp.orderFrontCharacterPalette(nil) }
                }
            }
            HStack(spacing: 6) {
                ForEach(ProfileColor.allCases, id: \.self) { c in
                    Button { color = c } label: {
                        Circle().fill(Color(nsColor: ProfileColorPalette.color(c)))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(c == color ? 0.85 : 0), lineWidth: 2).padding(-3))
                    }
                    .buttonStyle(.hitPlain)
                    .accessibilityLabel(Text(c.title))
                    .accessibilityAddTraits(c == color ? .isSelected : [])
                    .help(c.title)
                }
            }
            .padding(.horizontal, 3)
        }
        .padding(12)
    }

    /// Значок — один символ: из вставленного или выбранного в палитре берём последний.
    private var iconBinding: Binding<String> {
        Binding(get: { icon }, set: { v in icon = v.last.map(String.init) ?? "" })
    }
}
