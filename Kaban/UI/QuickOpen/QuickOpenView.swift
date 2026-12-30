import AppKit
import SwiftUI

/// Содержимое окна быстрого поиска: поле, группы результатов, подсказка клавиш.
struct QuickOpenView: View {
    @ObservedObject var model: QuickOpenModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let lq = model.layoutQuery {
                Text("Показаны результаты для «\(lq)»")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.top, 6)
            }
            if model.flat.isEmpty { empty } else { results }
            Divider()
            footer
        }
        .frame(minWidth: QuickOpenPanel.size.width, maxWidth: .infinity, minHeight: QuickOpenPanel.size.height, maxHeight: .infinity)
        .background(QuickOpenBackground())
        .ignoresSafeArea()   // заголовка у окна нет — поле с самого верха
        .onChange(of: model.selection) { _, _ in announceSelection() }
    }

    // MARK: Поле

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: model.linkURL != nil ? "link" : "magnifyingglass")
                .font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            QuickOpenField(model: model).frame(height: 28)
            if model.searching {
                ProgressView().controlSize(.small).accessibilityLabel(Text("Поиск в письмах и документах"))
            }
            if model.choices.count > 1 {
                Picker("Область поиска", selection: $model.filter) {
                    ForEach(model.choices, id: \.self) { choice in
                        Text(verbatim: choice.name).tag(choice)
                    }
                }
                .pickerStyle(.menu).labelsHidden().controlSize(.small).frame(width: 160)
                .accessibilityIdentifier("quickopen.filter")
                .help(String(localized: "Профиль и группа ограничивают поиск привязанными к ним материалами. Общие документы и заметки ищутся во всех результатах."))
            } else if let chip = scopeChip {
                Text(chip)
                    .font(.system(size: 11, weight: .medium)).lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .foregroundStyle(.secondary)
                    .help(scopeHelp)
                    .accessibilityLabel(scopeHelp)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
    }

    /// Чьи история и закладки ищутся.
    private var scopeChip: String? {
        if let url = model.linkURL { return QuickOpenSources.shortURL(url) }   // выбор профиля: чья ссылка
        return switch model.scope {
        case .controlCenter: String(localized: "Пульт")
        case .browser(let ref): ref.isPrivate ? String(localized: "Частное окно") : QuickOpenSources.owner(of: ref)
        }
    }

    private var scopeHelp: String {
        if let url = model.linkURL { return String(localized: "Ссылка откроется в выбранном профиле: \(url.absoluteString)") }
        return switch model.scope {
        case .controlCenter: String(localized: "Из пульта ищутся профили, вкладки и команды; история и закладки — из окна профиля")
        case .browser(let ref): ref.isPrivate
            ? String(localized: "Частное окно: история и закладки не ищутся")
            : String(localized: "История и закладки — только этого профиля")
        }
    }

    // MARK: Результаты

    private var results: some View {
        var starts: [Int] = []
        var n = 0
        for s in model.sections { starts.append(n); n += s.items.count }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(model.sections.enumerated()), id: \.element.id) { si, section in
                        Text(section.group == .materials && !Self.emptyIsNotFound(query: model.query)
                             ? String(localized: "Недавние материалы") : section.group.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 18).padding(.top, si == 0 ? 8 : 12).padding(.bottom, 3)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(Array(section.items.enumerated()), id: \.element.id) { i, item in
                            row(item, index: starts[si] + i)
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            .onChange(of: model.selection) { _, v in
                guard model.flat.indices.contains(v) else { return }
                proxy.scrollTo(model.flat[v].id)
            }
        }
    }

    /// Ширина места под цифру «⌘9» справа в строке.
    static let numberSlot: CGFloat = 24

    /// Запрос есть, а показать нечего (выбор профиля для ссылки, пустой список): так и сказать, а не повторять подсказку.
    static func emptyIsNotFound(query: String) -> Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func row(_ item: QuickOpenItem, index: Int) -> some View {
        let selected = index == model.selection
        return HStack(spacing: 10) {
            icon(item, selected: selected).frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 13.5)).lineLimit(1).truncationMode(.tail)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            Spacer(minLength: 8)
            if let badge = item.badge {
                Text(badge).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Color.white.opacity(0.22) : Color.primary.opacity(0.07)))
                    .foregroundStyle(selected ? Color.white : Color.secondary)
                    .fixedSize().layoutPriority(1)   // длинное название обрезается само, а клавиши справа остаются целыми
            }
            // Место под «⌘1…⌘9» есть у каждой строки, и у десятой тоже: подписи клавиш стоят одним столбцом (UK1).
            Text(verbatim: QuickOpenModel.numberLabel(at: index) ?? "").font(.system(size: 10.5, weight: .medium, design: .rounded)).monospacedDigit()
                .foregroundStyle(selected ? Color.white.opacity(0.75) : Color.secondary.opacity(0.7))
                .frame(width: Self.numberSlot, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .frame(minHeight: 36)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor : Color.clear))
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            guard let position = model.flat.firstIndex(where: { $0.id == item.id }) else { return }
            model.selection = position
            model.activate(alternate: NSEvent.modifierFlags.contains(.command))
        }
        .id(item.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.accessibilityLabel(item))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(model.primaryTitle(item))
        .accessibilityAction {
            guard let position = model.flat.firstIndex(where: { $0.id == item.id }) else { return }
            model.selection = position
            model.activate(alternate: false)
        }
    }

    @ViewBuilder private func icon(_ item: QuickOpenItem, selected: Bool) -> some View {
        if let img = item.image {
            Image(nsImage: img).resizable().interpolation(.high).frame(width: 16, height: 16)
        } else if let e = item.emoji {
            Text(e).font(.system(size: 16))
        } else {
            Image(systemName: item.symbol).font(.system(size: 14))
                .foregroundStyle(selected ? Color.white : Color.secondary)
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "sparkle.magnifyingglass").font(.system(size: 28)).foregroundStyle(.tertiary)
            Group {
                if model.searching { Text("Поиск в письмах и документах") }
                else if model.linkURL != nil { Text("Нет такого профиля") }
                else if Self.emptyIsNotFound(query: model.query) { Text("Ничего не найдено") }
                else { Text("Вкладка, профиль, #номер, команда или адрес") }
            }.foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Подсказка клавиш

    private var footer: some View {
        let item = model.selected
        return HStack(spacing: 14) {
            if model.flat.count > 1 { hint("↑↓", String(localized: "выбрать")) }   // выбирать не из чего — подсказки нет
            if model.webNeedsCommand {
                hint("⌘↩", String(localized: "Искать в интернете"))
            } else {
                if item != nil { hint("↩", model.primaryTitle(item)) }
                if let alt = model.alternateTitle(item) { hint("⌘↩", alt) }
            }
            if model.flat.count > 1 { hint("⌘1…9", String(localized: "по номеру")) }
            Spacer()
            hint("esc", String(localized: "закрыть"))
        }
        .padding(.horizontal, 18).padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            Text(key).font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.4)))
            Text(verbatim: text.prefix(1).lowercased() + text.dropFirst()).font(.system(size: 11))   // «выбрать · открыть окно · закрыть» — все со строчной
        }
        .foregroundStyle(.secondary)
    }

    /// VoiceOver: проговорить выбранный пункт при ходьбе стрелками (фокус остаётся в поле).
    private func announceSelection() {
        guard NSWorkspace.shared.isVoiceOverEnabled, let item = model.selected else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: model.accessibilityLabel(item), .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// Полупрозрачная подложка, как у Spotlight; сама подстраивается под светлую и тёмную тему.
struct QuickOpenBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}
