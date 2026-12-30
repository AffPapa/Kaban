// Почта, экран: левая часть плашки — список писем (системная таблица `MailTable`), пустые состояния, полоса «выбрано несколько»;
// окошки «Фильтры» и «Вид» (сортировка, плотность, части строки, группировка).
import AppKit
import SwiftUI

struct MailList: View {
    @ObservedObject var model: MailModel

    private var isCodes: Bool { model.source == .view(.codes) }

    var body: some View {
        VStack(spacing: 0) {
            if model.rows.isEmpty {
                MailEmptyList(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geo in
                    MailTable(model: model, look: MailRowLook(settings: isCodes ? MailViewSettings.codes(model.settings) : model.settings,
                                                              compact: geo.size.width < MailRowLook.compactBelow))
                }
            }
            if model.selection.count > 1 { Divider(); manyBar }
        }
    }

    /// Выбрано несколько писем: сохранить в папку, отметить.
    private var manyBar: some View {
        let keys = Array(model.selection)
        return HStack(spacing: 8) {
            Text(verbatim: MailWords.selected(keys.count)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Button(MailWords.markRead) { Task { await model.setRead(true, keys) } }
            Button(MailWords.saveToFolder) { MailSave.askAndSaveMany(model, keys: model.rows.filter { model.selection.contains($0.key) }) }
        }
        .padding(.horizontal, 12).frame(height: 40)
    }
}

/// Пустой список: ничего не найдено, ящик не работает, кодов нет, писем пока нет — каждый раз с понятной кнопкой.
struct MailEmptyList: View {
    @ObservedObject var model: MailModel

    var body: some View {
        if !model.search.trimmingCharacters(in: .whitespaces).isEmpty {
            ContentUnavailableView {
                Label(MailWords.nothingFound, systemImage: "magnifyingglass")
            } description: {
                Text(verbatim: MailWords.noMailFiltered)
            } actions: {
                Button(MailWords.resetSearch) { model.clearFilters() }
            }
        } else if model.isFiltered {
            ContentUnavailableView {
                Label(MailWords.nothingFound, systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(verbatim: MailWords.noMailFiltered)
            } actions: {
                Button(MailWords.resetFilters) { model.clearFilters() }
            }
        } else if let box = model.scopeBroken.first {
            // Ящик (или ящик выбранного профиля) стоит: прокси профиля не отвечает, нет пароля приложения и т. п.
            ContentUnavailableView {
                Label(MailWords.boxTrouble, systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: MailWords.troubleLine(box.address, model.reasonWords(box)))
            } actions: {
                Button(MailWords.checkNow) { model.check([box.id]) }
                Button(MailWords.fixButton) { model.panel = .fix(box.id) }
            }
        } else if model.source == .view(.codes) {
            ContentUnavailableView {
                Label(MailWords.noCodes, systemImage: "number.square")
            } description: {
                Text(verbatim: MailWords.noCodesNote)
            } actions: {
                Button(MailWords.checkNow) { model.check(Array(model.scopeBoxes ?? [])) }
            }
        } else {
            ContentUnavailableView {
                Label(model.source == .view(.all) ? MailWords.noMailInBox : MailWords.noMail, systemImage: "tray")
            } description: {
                Text(verbatim: MailWords.noMailNote)
            } actions: {
                Button(MailWords.checkNow) { model.check(Array(model.scopeBoxes ?? [])) }
            }
        }
    }
}

extension MailViewSettings {
    /// Вид «Коды» — всегда плотная лента в одну строку.
    static func codes(_ base: MailViewSettings) -> MailViewSettings {
        var s = base
        s.density = .oneLine
        return s
    }
}

/// Окошко «Фильтры»: на время показа (постоянное меню следило бы за всей моделью списка).
struct MailFiltersMenu: View {
    @ObservedObject var model: MailModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(MailQuick.allCases) { q in
                Toggle(MailWords.quick(q), isOn: Binding(get: { model.quick.contains(q) },
                                                         set: { on in if on { model.quick.insert(q) } else { model.quick.remove(q) } }))
            }
            Toggle(MailWords.withAttachments, isOn: $model.onlyAttachments)
            Divider()
            Button(MailWords.resetFilters) { model.clearFilters() }.disabled(!model.isFiltered)
        }
        .padding(14).frame(width: 230, alignment: .leading)
    }
}

/// Окошко «Вид»: сортировка, плотность, части строки, группировка — запоминается на каждый вид отдельно.
struct MailLookMenu: View {
    @ObservedObject var model: MailModel
    let hidesDensity: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(MailWords.sorting, selection: bind(\.sort)) {
                Text(verbatim: MailWords.sortDate).tag(MailSort.date)
                Text(verbatim: MailWords.sortSender).tag(MailSort.sender)
                Text(verbatim: MailWords.sortBox).tag(MailSort.box)
            }
            Picker(MailWords.grouping, selection: bind(\.grouping)) {
                Text(verbatim: MailWords.groupNone).tag(MailGrouping.none)
                Text(verbatim: MailWords.groupDay).tag(MailGrouping.day)
                Text(verbatim: MailWords.groupBox).tag(MailGrouping.box)
            }
            if !hidesDensity {
                Picker(MailWords.density, selection: bind(\.density)) {
                    Text(verbatim: MailWords.twoLines).tag(MailDensity.twoLines)
                    Text(verbatim: MailWords.oneLine).tag(MailDensity.oneLine)
                }
                .pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: MailWords.rowParts).font(.caption).foregroundStyle(.secondary)
                Toggle(MailWords.partBox, isOn: bind(\.showsBoxLabel))
                Toggle(MailWords.partPreview, isOn: bind(\.showsPreview))
                Toggle(MailWords.partTime, isOn: bind(\.showsTime))
            }
            Text(verbatim: MailWords.lookNote).font(.caption).foregroundStyle(.secondary).summaryLineText()
        }
        .padding(14).frame(width: 300)
    }

    private func bind<T: Equatable>(_ path: WritableKeyPath<MailViewSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: path] }, set: { value in model.changeSettings { $0[keyPath: path] = value } })
    }
}
