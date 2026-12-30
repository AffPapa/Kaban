import SwiftUI

/// Кнопка «Фильтр» рядом с поиском. Условия — во всплывающем окошке, а не в меню: меню macOS закрывается после каждой
/// галочки, и отметить «Бан» и «Пауза» значило открыть его дважды. Здесь видно всё отмеченное, таблица меняется сразу.
struct ProfileFilterButton: View {
    @ObservedObject var model: ProfilesModel
    /// В просторном окне — со словом, а не одним значком (`PultScale.wordsFrom`).
    var titled = false
    @State private var shown = false

    var body: some View {
        let f = model.quickFilter
        Button { shown.toggle() } label: {
            Label("Фильтр", systemImage: f.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .labelStyle(PultBarLabelStyle(titled: titled))
        }
        .help(f.isActive ? String(localized: "Фильтр: \(f.title)") : String(localized: "Показать только профили, которые подходят под все выбранные условия. В одном условии можно отметить несколько значений"))
        .popover(isPresented: $shown, arrowEdge: .bottom) { ProfileFilterPopover(model: model) { shown = false } }
    }
}

/// Как сочетаются отметки одного раздела окошка «Фильтр» — так, как считает `ProfileQuickFilter.accepts`.
enum ProfileFilterRule {
    /// Этап, прокси, группа, тег, страна: профиль подходит под любое из отмеченных значений.
    case any
    /// «Ещё условия»: каждая отметка — отдельное условие, профиль должен подойти под все.
    case every

    var title: String {
        switch self {
        case .any: String(localized: "Любое из выбранных")
        case .every: String(localized: "Каждое выбранное")
        }
    }

    /// Строка наверху окошка: как сочетаются сами разделы.
    static var betweenSections: String { String(localized: "Все условия: профиль должен подойти под каждый раздел, где что-то отмечено.") }
}

/// Поиск внутри окошка «Фильтр»: начал печатать — остались подходящие этапы, группы, теги и страны.
enum ProfileFilterSearch {
    /// С какого числа значений (этапы, группы, теги и страны вместе) показывается поле поиска: в коротком окошке
    /// всё и так на виду.
    static let fieldFrom = 12

    static func showsField(values: Int, typed: String) -> Bool { values >= fieldFrom || !typed.isEmpty }

    /// Подходит ли название под набранное: каждое слово запроса должно встретиться; регистр и «ё» не важны
    /// (как в поиске профилей). Пустой запрос подходит всему.
    static func matches(_ title: String, _ typed: String) -> Bool {
        let words = ProfileSearch.words(typed)
        guard !words.isEmpty else { return true }
        let text = ProfileSearch.fold(title)
        return words.allSatisfy(text.contains)
    }

    static func pick<T>(_ all: [T], _ typed: String, title: (T) -> String) -> [T] {
        ProfileSearch.words(typed).isEmpty ? all : all.filter { matches(title($0), typed) }
    }
}

/// Условия складываются «и», отмеченные значения одного условия — «или». Ничего не отмечено — условие не действует.
struct ProfileFilterPopover: View {
    @ObservedObject var model: ProfilesModel
    let close: () -> Void
    /// Набранное в поле «Найти…»: остаются только подходящие значения.
    @State var find = ""
    /// Галочка «Сохранить также поисковый запрос» для нового списка.
    @State private var withQuery = false

    private static let columns = [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)]

    private struct Check: Identifiable {
        let title: String
        let isOn: Binding<Bool>
        var disabled = false
        /// Чем значение отличается от соседей с тем же названием (две группы «Клиенты»); пусто — названием.
        var key = ""
        var id: String { key.isEmpty ? title : key }
    }

    var body: some View {
        let f = model.quickFilter
        let cache = ProfileListCache.shared
        let groups = cache.groups, tags = cache.tags, countries = ProfileFilterData.shared.countries
        let searching = !ProfileSearch.words(find).isEmpty
        let stages = stageChecks(f), proxies = proxyChecks, other = otherChecks
        let groupChecks = self.groupChecks(groups), tagChecks = self.tagChecks(tags), countryChecks = self.countryChecks(countries)
        let idle = ProfileFilterSearch.matches(String(localized: "Давно не открывался"), find)
        let nothing = searching && stages.isEmpty && proxies.isEmpty && other.isEmpty && groupChecks.isEmpty && tagChecks.isEmpty
            && countryChecks.isEmpty && !idle
        VStack(alignment: .leading, spacing: 0) {
            if ProfileFilterSearch.showsField(values: ProfileStages.all.count + groups.count + tags.count + countries.count, typed: find) {
                findField.padding([.horizontal, .top], 12).padding(.bottom, 2)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !searching {
                        Text(ProfileFilterRule.betweenSections).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                    if !stages.isEmpty { section("Этап", .any, stages) }
                    if !proxies.isEmpty { section("Прокси", .any, proxies) }
                    if !other.isEmpty { section("Ещё условия", .every, other) }
                    if idle {
                        Picker("Давно не открывался", selection: $model.quickFilter.idleDays) {
                            Text("Неважно").tag(Int?.none)
                            ForEach(ProfileQuickFilter.idleChoices, id: \.self) { Text(ProfileQuickFilter.days($0)).tag(Int?.some($0)) }
                        }
                    }
                    if searching {
                        // Идёт поиск: длинные списки раскрыты, в них только подходящее.
                        if !groupChecks.isEmpty { found("Группа", groupChecks) }
                        if !tagChecks.isEmpty { found("Тег", tagChecks) }
                        if !countryChecks.isEmpty { found("Страна прокси", countryChecks) }
                        if nothing {
                            Text("Ничего не найдено: «\(find.trimmingCharacters(in: .whitespaces))»").foregroundStyle(.secondary)
                                .lineLimit(2).frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 8)
                        }
                    } else {
                        lists(f, groups: groupChecks, tags: tagChecks, countries: countryChecks)
                    }
                }
                .lineLimit(1)
                .padding(16)
            }
            Divider()
            footer(f).padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 400)
        .frame(maxHeight: 560)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Поле поиска

    private var findField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Найти этап, группу, тег или страну", text: $find)
                .textFieldStyle(.plain)
                .accessibilityLabel(Text("Найти этап, группу, тег или страну"))
            if !find.isEmpty {
                Button { find = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.hitPlain)
                    .accessibilityLabel(Text("Очистить поиск"))
                    .help("Очистить поиск")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    // MARK: Значения разделов (уже отобранные набранным)

    private func stageChecks(_ f: ProfileQuickFilter) -> [Check] {
        let all = ProfileStages.all.map { s in
            Check(title: s.title, isOn: Binding(get: { model.quickFilter.hasStage(s.title) }, set: { model.quickFilter.setStage(s.title, $0) }))
        } + [Check(title: String(localized: "Без этапа"), isOn: pick(\.statuses, ""))]
        return ProfileFilterSearch.pick(all, find, title: \.title)
    }

    private var proxyChecks: [Check] {
        ProfileFilterSearch.pick(ProfileQuickFilter.Proxy.allCases.map { Check(title: $0.title, isOn: pick(\.proxies, $0)) }, find, title: \.title)
    }

    private var otherChecks: [Check] {
        let attentionOn = ProfileAttention.shared.isOn
        return ProfileFilterSearch.pick([
            Check(title: String(localized: "Есть аккаунты"), isOn: accounts(true)),
            Check(title: String(localized: "Нет аккаунтов"), isOn: accounts(false)),
            Check(title: String(localized: "Есть непрочитанное"), isOn: $model.quickFilter.unread),
            Check(title: String(localized: "Закреплённые"), isOn: $model.quickFilter.pinned),
            // В самом списке «Требует внимания» условие и так действует — там оно отмечено и не снимается.
            Check(title: String(localized: "Требует внимания"), isOn: attentionOn ? .constant(true) : $model.quickFilter.attention, disabled: attentionOn),
        ], find, title: \.title)
    }

    private func groupChecks(_ groups: [ProfileGroup]) -> [Check] {
        let all = [Check(title: String(localized: "Без группы"), isOn: pick(\.groups, .ungrouped))]
            + groups.map { Check(title: $0.name, isOn: pick(\.groups, .id($0.id)), key: $0.id.uuidString) }
        return ProfileFilterSearch.pick(all, find, title: \.title)
    }

    private func tagChecks(_ tags: [ProfileTag]) -> [Check] {
        ProfileFilterSearch.pick(tags.map { Check(title: $0.name, isOn: pick(\.tags, $0.name)) }, find, title: \.title)
    }

    private func countryChecks(_ countries: [String]) -> [Check] {
        ProfileFilterSearch.pick(countries.map { Check(title: ProfileFilterData.countryName($0), isOn: pick(\.countries, $0)) }, find, title: \.title)
    }

    // MARK: Разделы

    /// Списки, которые бывают длинными, — свёрнуты; отмеченное видно в заголовке.
    @ViewBuilder private func lists(_ f: ProfileQuickFilter, groups: [Check], tags: [Check], countries: [Check]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if groups.count > 1 || !f.groups.isEmpty {
                DisclosureRow(f.groups.isEmpty ? "Группа" : "Группа: \(f.groupTitle)") { list(groups) }
            }
            if !tags.isEmpty || !f.tags.isEmpty {
                DisclosureRow(f.tags.isEmpty ? "Тег" : "Тег: \(f.tagTitle)") { list(tags) }
            }
            if !countries.isEmpty || !f.countries.isEmpty {
                DisclosureRow(f.countries.isEmpty ? "Страна прокси" : "Страна: \(f.countryTitle)") { list(countries) }
            }
        }
    }

    private func header(_ title: LocalizedStringKey, _ rule: ProfileFilterRule) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline)
            Spacer(minLength: 8)
            Text(rule.title).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func section(_ title: LocalizedStringKey, _ rule: ProfileFilterRule, _ checks: [Check]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header(title, rule)
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 6) {
                ForEach(checks) { c in Toggle(c.title, isOn: c.isOn).disabled(c.disabled) }
            }
        }
    }

    /// Найденное в длинном списке: раскрыто, под заголовком с правилом.
    private func found(_ title: LocalizedStringKey, _ checks: [Check]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header(title, .any)
            LazyVStack(alignment: .leading, spacing: 6) { ForEach(checks) { c in Toggle(c.title, isOn: c.isOn) } }
        }
    }

    private func list(_ checks: [Check]) -> some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            Text(ProfileFilterRule.any.title).font(.caption).foregroundStyle(.secondary)
            ForEach(checks) { c in Toggle(c.title, isOn: c.isOn) }
        }
        .padding(.leading, 17)
    }

    // MARK: Низ: список и сброс

    @ViewBuilder private func footer(_ f: ProfileQuickFilter) -> some View {
        let typed = ProfileSavedLists.cleanQuery(model.query)
        let open = model.activeList.flatMap(ProfileSavedLists.list)
        VStack(alignment: .leading, spacing: 8) {
            if let open {
                // Открыт свой список: галочка говорит, помнит ли он текст поиска; отметить — записать нынешний.
                if open.query != nil || typed != nil {
                    Toggle(isOn: Binding(get: { open.query != nil }, set: { model.setListQuery(open.id, $0 ? typed : nil) })) {
                        queryLabel(open.query ?? typed)
                    }
                    .help("Список запомнит текст из поля поиска и подставит его при открытии. Чтобы заменить запомненный текст, снимите галочку и поставьте снова")
                }
            } else if let typed, model.canSaveList {
                Toggle(isOn: $withQuery) { queryLabel(typed) }
                    .help("Список запомнит и текст из поля поиска. Без галочки сохраняются только условия фильтра")
            }
            HStack {
                Button("Сохранить как список") { close(); model.saveCurrentAsList(withQuery: withQuery) }
                    .disabled(!model.canSaveList || model.activeList != nil)
                Spacer()
                Button("Сбросить фильтр") { model.quickFilter = ProfileQuickFilter() }.disabled(!f.isActive)
            }
        }
        .lineLimit(1)
    }

    private func queryLabel(_ text: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Сохранить также поисковый запрос")
            if let text { Text(verbatim: "«\(text)»").font(.caption).foregroundStyle(.secondary).truncationMode(.middle) }
        }
    }

    /// Галочка одного значения: отметка добавляет, а не заменяет.
    private func pick<T: Hashable>(_ path: WritableKeyPath<ProfileQuickFilter, Set<T>>, _ value: T) -> Binding<Bool> {
        Binding(get: { model.quickFilter[keyPath: path].contains(value) },
                set: { if $0 { model.quickFilter[keyPath: path].insert(value) } else { model.quickFilter[keyPath: path].remove(value) } })
    }

    private func accounts(_ value: Bool) -> Binding<Bool> {
        Binding(get: { model.quickFilter.hasAccounts == value }, set: { model.quickFilter.hasAccounts = $0 ? value : nil })
    }
}
