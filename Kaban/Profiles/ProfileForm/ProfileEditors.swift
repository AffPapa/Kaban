import AppKit
import SwiftUI

/// Карточка справа: всё сохраняется само, без кнопки «Сохранить» и вопросов. Прокси, защита и отпечаток
/// открытого профиля вступают после перезапуска его окна — об этом полоска внизу с кнопкой «Перезапустить».
struct ProfileDraftEditor: View {
    @ObservedObject var draft: ProfileDraft
    let focusName: Bool
    /// У профиля есть окна (передаётся из карточки — она следит за окнами).
    var isOpen = false
    /// С какой вкладки начать (снимки для проверки глазами).
    var startTab = ProfileFormBody.Tab.basics
    @State private var tab = 0
    @State private var savedTick = 0
    @FocusState private var nameFocused: Bool
    @Environment(\.undoManager) private var undoManager
    @ObservedObject private var legacy = LegacyAccountsStatus.shared

    var body: some View {
        let _ = savedTick
        VStack(spacing: 0) {
            ProfileFormBody(profile: $draft.profile, tagsText: $draft.tagsText, tab: $tab, compact: true, nameFocused: $nameFocused)
                .id(draft.formToken)
                .onSubmit { draft.autosave() }
            if draft.applyEdited && isOpen { restartBar }
            if let line = legacy.line(for: draft.id) { legacyBar(line) }
            Divider()
            footer
        }
        .background {
            // ⌘S по привычке — сохранить сразу, не дожидаясь паузы.
            Button("Сохранить") { draft.autosave() }.keyboardShortcut("s", modifiers: .command).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .onChange(of: draft.profile) { _, _ in draft.scheduleAutosave() }
        .onChange(of: draft.tagsText) { _, _ in draft.scheduleAutosave() }
        .onChange(of: nameFocused) { _, focused in if !focused { draft.autosave() } }
        .onChange(of: isOpen) { _, open in if !open { draft.autosave() } }
        .task(id: draft.savedAt) {
            guard draft.savedAt != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            savedTick += 1
        }
        .onAppear {
            draft.undoManager = undoManager
            tab = startTab
            if focusName { tab = ProfileFormBody.Tab.basics; DispatchQueue.main.async { nameFocused = true } }
        }
        .onDisappear { draft.autosave() }
    }

    /// Правки защиты у открытого профиля: вступят, когда окно перезапустится (само или кнопкой).
    private var restartBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "arrow.clockwise.circle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text("Вступит после перезапуска окна").font(.caption).lineLimit(2)
                Spacer(minLength: 4)
                if draft.applying { ProgressView().controlSize(.small) }
                Button("Вернуть") { draft.revertApply() }
                    .buttonStyle(.hitBorderless(glow: false))
                    .help("Вернуть прокси, защиту и устройство как было")
                Button("Перезапустить") { Task { await draft.applyChecked() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.applying)
                    .help("Перезапустить окно профиля сейчас — вкладки откроются заново, недописанное на страницах пропадёт")
            }
            .controlSize(.small)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Color.orange.opacity(0.1))
            .accessibilityElement(children: .contain)
        }
    }

    /// Перенос скрытых строк бывших «Аккаунтов» в «Пароли»: ждут (Связка ключей недоступна) или перенесены.
    private func legacyBar(_ line: LegacyAccountsStatus.Line) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Text(Self.legacyText(line)).font(.caption).lineLimit(3)
                Spacer(minLength: 4)
                if case .moved = line {
                    Button("Показать") { legacy.dismissMoved(draft.id); ControlCenter.show(.passwords(profile: draft.id)) }
                } else {
                    Button("Повторить попытку") { LegacyAccountsMigration.runSecrets() }
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .accessibilityElement(children: .contain)
        }
    }

    static func legacyText(_ line: LegacyAccountsStatus.Line) -> String {
        switch line {
        case .waiting(let n): return String(localized: "Скрытые строки ждут переноса в «Пароли»: \(n) — Связка ключей недоступна")
        case .keychainUnavailable: return String(localized: "Связка ключей недоступна — скрытые строки профилей перенесём позже")
        case .moved(let n): return String(localized: "Скрытые строки перенесены в «Пароли»: \(n)")
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if draft.applying {
                Text("Проверяем прокси…").foregroundStyle(.secondary)
            } else if draft.saveFailed {
                Label("Не сохранилось — попробуйте ещё раз", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help("База не приняла запись. Правка осталась в полях: измените поле ещё раз или нажмите ⌘S.")
            } else if let at = draft.savedAt, Date().timeIntervalSince(at) < 3 {
                Label("Сохранено", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Text(Self.datesLine(draft.profile)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .font(.caption)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    /// «Создан 3 дек. 2026 · открывался 2 часа назад».
    static func datesLine(_ p: Profile) -> String {
        let created = p.createdAt.formatted(date: .abbreviated, time: .omitted)
        let last = p.lastOpenedAt.map { $0.formatted(.relative(presentation: .named)) }
        return last.map { String(localized: "Создан \(created) · открывался \($0)") }
            ?? String(localized: "Создан \(created) · ещё не открывался")
    }
}

/// Полная форма «Новый профиль» («Дополнительно…» из короткого листа): создать и открыть.
struct ProfileEditor: View {
    @State private var profile: Profile
    let done: (UUID?) -> Void
    @State private var tagsText: String
    @State private var tab = 0
    @State private var busy = false
    @State private var work: Task<Void, Never>?
    @FocusState private var nameFocused: Bool

    init(profile: Profile, groupID: UUID? = nil, tags: String = "", onDone: @escaping (UUID?) -> Void) {
        _profile = State(initialValue: Self.prepared(profile, groupID: groupID))
        _tagsText = State(initialValue: tags)
        self.done = onDone
    }

    var body: some View {
        VStack(spacing: 0) {
            ProfileFormBody(profile: $profile, tagsText: $tagsText, tab: $tab, compact: false, nameFocused: $nameFocused)
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small); Text("Проверяем прокси…").font(.caption).foregroundStyle(.secondary) }
                Button("Отмена") { work?.cancel(); done(nil) }.keyboardShortcut(.cancelAction)
                Button("Создать и открыть") { work = Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
                    .help("Создать и открыть — ⌘↩ из любого поля, в том числе из заметки")
                // ⌘↩ — то же из любого поля (в заметке Ввод — новая строка).
                Button("Создать и открыть") { work = Task { await save() } }
                    .keyboardShortcut(ProfileCreateKeys.createAndOpen)
                    .disabled(busy)
                    .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
            }
            .padding(16)
        }
        .frame(width: 600, height: 560)
    }

    /// Профили, которым шаблон включил экономию трафика, пока они ещё в полной форме (в базе их нет): выключатель
    /// хранится отдельно от профиля и ставится после записи. Отменённая форма оставляет здесь только номер.
    static var trafficForNew = Set<UUID>()

    /// Профиль для полной формы: новый профиль всегда с защитным отпечатком — не важно, открывали ли вкладку «Защита».
    static func prepared(_ profile: Profile, groupID: UUID?) -> Profile {
        var p = profile
        if p.groupID == nil { p.groupID = groupID }
        if p.fingerprintJSON.isEmpty { p.fingerprintJSON = FingerprintGenerator.newDefaultJSON(proxy: BrowserApp.shared.proxies.proxy(p.proxyID)) }
        return p
    }

    @MainActor private func save() async {
        let app = BrowserApp.shared
        // Непроверенный прокси сначала проверяем — отпечаток сразу совпадёт с его поясом и местом.
        if let pid = profile.proxyID, app.proxies.proxy(pid)?.lastStatus != "ok" {
            busy = true
            _ = await app.proxies.check(pid)
            busy = false
            guard !Task.isCancelled else { return }   // пока прокси проверялся, нажали «Отмена»
            guard profile.proxyID == pid else { return }   // выбрали другой прокси — проверен не он: «Создать» нажмут заново
        }
        profile.sortOrder = (app.profiles.profiles.map(\.sortOrder).max() ?? 0) + 1
        profile.name = ProfileCreator.resolvedName(profile.name, groupID: profile.groupID)   // название стёрли — имя само
        let px = app.proxies.proxy(profile.proxyID)
        if profile.fingerprintJSON.isEmpty { profile.fingerprintJSON = FingerprintGenerator.newDefaultJSON(proxy: px) }
        FingerprintGenerator.autoFit(&profile, proxy: px)
        if profile.icon.trimmingCharacters(in: .whitespaces).isEmpty { profile.icon = "🐗" }
        // База не приняла — профиля нет: окно не открываем, форма остаётся со всем набранным.
        guard app.profiles.save(profile) else { app.profiles.massWriteFailed(1); return }
        app.profiles.setTags(profile.id, tagsText.split(separator: ",").map(String.init))
        ProfileSites.shared.commitDraft(profile.id)
        // То же, что делает короткая форма после записи: экономия трафика из шаблона и постановка на прогрев.
        if Self.trafficForNew.remove(profile.id) != nil { TrafficSaver.shared.enableForNew([profile.id]) }
        AutoWarm.shared.profilesCreated([profile.id])
        app.windows.openWindow(profile: .persistent(profile.id), urls: [])
        done(profile.id)
    }
}
