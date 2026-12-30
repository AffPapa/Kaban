import AppKit
import SwiftUI

/// «Сделать как у…»: перенести настройки одного профиля на выделенные — одной правкой с одним «Вернуть».
/// Прокси и устройство по умолчанию не отмечены: одинаковые помогают сайту связать профили между собой.
/// Свой рисунок и звук (зерно маскировки), часовой пояс и место у каждого профиля остаются своими всегда.
/// Сайты профиля, экономия трафика, защита от утечек и быстрые ответы — отдельными галочками, по умолчанию выключены.
/// Пароли, куки, логины прокси и отпечаток устройства по этому пути не переносятся никогда (кроме «Устройства»).
struct LikeProfile: Equatable {
    struct Parts: OptionSet, Hashable {
        let rawValue: Int
        static let group = Parts(rawValue: 1), tags = Parts(rawValue: 2), stage = Parts(rawValue: 4)
        static let proxy = Parts(rawValue: 8), device = Parts(rawValue: 16)
        static let sites = Parts(rawValue: 32), traffic = Parts(rawValue: 64), leak = Parts(rawValue: 128), replies = Parts(rawValue: 256)
        static let safe: Parts = [.group, .tags, .stage]
        /// Что лежит не в записи профиля, а в настройках, и возвращается своим «Вернуть».
        static let extras: Parts = [.sites, .traffic, .leak, .replies]
    }

    var sample: UUID?
    var parts = Parts.safe

    /// Кому переносить: все, кроме самого образца.
    func targets(_ ids: [UUID]) -> [UUID] { ids.filter { $0 != sample } }

    /// Можно ли взять это у образца. Образец без прокси не «передаёт» прямой выход: это делают пунктом «Без прокси».
    @MainActor func has(_ part: Parts) -> Bool {
        guard let p = sample.flatMap({ BrowserApp.shared.profiles.profile($0) }) else { return false }
        switch part {
        case .proxy: return BrowserApp.shared.proxies.proxy(p.proxyID) != nil
        case .device: return FingerprintConfig.decode(p.fingerprintJSON) != nil
        case .sites: return !ProfileSites.shared.sites(p.id).isEmpty   // пустой набор образца не «стирает» чужой
        case .replies: return !QuickReplies.list(p.id).isEmpty
        default: return true
        }
    }

    @MainActor @discardableResult
    func apply(to ids: [UUID], model: ProfilesModel) -> [UUID] {
        let app = BrowserApp.shared, store = app.profiles
        let list = targets(ids)
        guard let sample, let from = store.profile(sample), !list.isEmpty else { return [] }
        let px = parts.contains(.proxy) ? app.proxies.proxy(from.proxyID) : nil
        let device = parts.contains(.device) ? FingerprintConfig.decode(from.fingerprintJSON) : nil
        let tags = store.tags(of: sample).map(\.name)
        var fields: ProfileBulkFields = []
        if parts.contains(.group) { fields.insert(.group) }
        if parts.contains(.tags) { fields.insert(.tags) }
        if parts.contains(.stage) { fields.insert(.status) }
        if px != nil { fields.insert(.proxy) }
        if device != nil { fields.insert(.device) }
        let extra = parts.intersection(.extras)
        guard !fields.isEmpty || !extra.isEmpty else { return [] }
        guard !fields.isEmpty else { return applyExtras(extra, from: from, to: list) }
        // Сайты, трафик, утечки и ответы — первыми: их возврат входит в то же одно «Вернуть».
        let more = extra.isEmpty ? nil : changeExtras(extra, from: from, to: list)

        let network = list.filter { id in store.profile(id).map { px != nil && $0.proxyID != px?.id } ?? false }
        let before = Dictionary(list.compactMap { id in store.profile(id).map { (id, $0.fingerprintJSON) } }, uniquingKeysWith: { a, _ in a })
        let changed = model.bulkEdit(list, fields: fields, actionName: String(localized: "перенос настроек"),
                                     message: { String(localized: "Как у «\(from.name)» — профилей: \(max($0, more?.changed.count ?? 0))") }, toast: true,
                                     alsoUndo: more?.undo) {
            if parts.contains(.group) { store.setGroup(list, from.groupID) }
            // «Прогрев», который образцу на время поставил автомат, — не его этап: получателям уходит «без этапа»,
            // как в файле профиля и в таблице (`ownStage`), иначе чужой «Прогрев» остался бы у них навсегда.
            if parts.contains(.stage) { store.setStatus(list, from.stageAuto ? "" : from.status) }
            // Теги — заменой одной транзакцией: база не приняла новые связи — прежние теги остаются на месте.
            if parts.contains(.tags) { store.replaceTags(list, with: tags) }
            guard px != nil || device != nil else { return }
            store.update(ids: list) { p in
                if let device { p.fingerprintJSON = Self.device(device, own: p.fingerprintJSON).json }
                if let px, p.proxyID != px.id { p.proxyID = px.id }
                FingerprintGenerator.autoFit(&p, proxy: app.proxies.proxy(p.proxyID))
            }
        }
        // Открытые профили перечитывают настройки, только если сменились прокси или устройство.
        let moved = Set(network)
        for id in changed where moved.contains(id) || store.profile(id)?.fingerprintJSON != before[id] { app.reapplyProfile(id) }
        if let px, px.lastStatus != "ok", !network.isEmpty { Task { await ProfileProxyFit.checkThenFit(network, proxyID: px.id) } }
        guard let more else { return changed }
        if changed.isEmpty { offerExtras(more, from: from) }   // основная правка ничего не поменяла и «Вернуть» не предложила
        let main = Set(changed)
        return changed + more.changed.filter { !main.contains($0) }
    }

    /// Что у профиля лежит в настройках: сайты, экономия трафика, быстрые ответы и защита от утечек.
    @MainActor struct ExtraState: Equatable {
        var sites: [PinnedSite], traffic: Bool, leak: LeakSettings, replies: [QuickReply]

        init(_ p: Profile) {
            sites = ProfileSites.shared.sites(p.id)
            traffic = TrafficSaver.shared.isOn(p.id)
            leak = p.leak
            replies = QuickReplies.list(p.id)
        }
    }

    /// Что поменяли настройки и как это вернуть.
    struct ExtraChange {
        var changed: [UUID]
        var undo: @MainActor () -> Void
    }

    /// Перенести только настройки — со своим «Вернуть». Возвращает изменённые профили.
    @MainActor @discardableResult
    func applyExtras(_ extra: Parts, from: Profile, to list: [UUID]) -> [UUID] {
        guard let done = changeExtras(extra, from: from, to: list) else { return [] }
        offerExtras(done, from: from)
        return done.changed
    }

    @MainActor private func offerExtras(_ done: ExtraChange, from: Profile) {
        UndoCenter.offer(String(localized: "Как у «\(from.name)» (сайты, трафик, утечки, ответы) — профилей: \(done.changed.count)"),
                         actionName: String(localized: "перенос настроек"), undo: done.undo)
    }

    /// Перенести сайты, экономию трафика, защиту от утечек и быстрые ответы образца. Быстрые ответы копируются
    /// с новыми номерами. nil — менять нечего.
    @MainActor
    private func changeExtras(_ extra: Parts, from: Profile, to list: [UUID]) -> ExtraChange? {
        let app = BrowserApp.shared, store = app.profiles
        let sample = ExtraState(from)
        var before: [UUID: ExtraState] = [:]
        for id in list { if let p = store.profile(id) { before[id] = ExtraState(p) } }
        var changed: [UUID] = [], leakMoved: [UUID] = []
        // Что у профиля действительно перенеслось и каким он после этого стал: «Вернуть» возвращает только это
        // и только там, где с тех пор ничего не меняли.
        var done: [UUID: (parts: Parts, after: ExtraState)] = [:]
        for id in list {
            guard let was = before[id] else { continue }
            var moved: Parts = []
            if extra.contains(.sites), !sample.sites.isEmpty, was.sites != sample.sites {
                ProfileSites.shared.adopt(id, sample.sites)
                if ProfileSites.shared.sites(id) != was.sites { moved.insert(.sites) }
            }
            if extra.contains(.traffic), was.traffic != sample.traffic {
                TrafficSaver.shared.setOn(id, sample.traffic)
                if TrafficSaver.shared.isOn(id) != was.traffic { moved.insert(.traffic) }
            }
            if extra.contains(.replies), !sample.replies.isEmpty, was.replies.map(\.text) != sample.replies.map(\.text) {
                QuickReplies.save(sample.replies.map { QuickReply(text: $0.text) }, profile: id)
                if QuickReplies.list(id).map(\.text) != was.replies.map(\.text) { moved.insert(.replies) }
            }
            // Защита считается перенесённой, только когда база запись приняла: иначе ни перезапуска окна, ни «Вернуть».
            if extra.contains(.leak), was.leak != sample.leak,
               store.update(ids: [id], { $0.leak = sample.leak }), store.profile(id)?.leak == sample.leak {
                leakMoved.append(id)
                moved.insert(.leak)
            }
            guard !moved.isEmpty, let p = store.profile(id) else { continue }
            changed.append(id)
            done[id] = (moved, ExtraState(p))
        }
        leakMoved.forEach { app.reapplyProfile($0) }   // защита ставится в страницу при загрузке: открытый профиль перечитывает её
        guard !changed.isEmpty else { return nil }
        let touched = changed
        return ExtraChange(changed: touched) {
            let app = BrowserApp.shared
            for id in touched {
                // Профиль за это время удалили навсегда (или удаляют) — его сайты и ответы в настройки не возвращаются.
                guard let was = before[id], let d = done[id], let p = app.profiles.profile(id), p.state != .pendingDeletion else { continue }
                let now = ExtraState(p)
                if d.parts.contains(.sites), now.sites == d.after.sites { ProfileSites.shared.forget(id); ProfileSites.shared.adopt(id, was.sites) }
                if d.parts.contains(.traffic), now.traffic == d.after.traffic { TrafficSaver.shared.setOn(id, was.traffic) }
                if d.parts.contains(.replies), now.replies == d.after.replies { QuickReplies.save(was.replies, profile: id) }
                if d.parts.contains(.leak), now.leak == d.after.leak, app.profiles.update(ids: [id], { $0.leak = was.leak }) { app.reapplyProfile(id) }
            }
        }
    }

    /// Mac и режим — как у образца; зерно, часовой пояс, место и язык — свои.
    static func device(_ sample: FingerprintConfig, own json: String) -> FingerprintConfig {
        var c = sample
        let own = FingerprintConfig.decode(json)
        c.seed = own.map(\.seed).flatMap { $0 == 0 || $0 == sample.seed ? nil : $0 } ?? FingerprintGenerator.randomSeed()
        c.timezone = own?.timezone ?? ""
        c.language = own?.language ?? ""
        c.geoLat = own?.geoLat
        c.geoLon = own?.geoLon
        return c
    }
}

@MainActor
extension ProfileStore {
    /// Заменить теги многих профилей одним набором: одна транзакция, одна чистка пустых тегов, одна рассылка —
    /// сколько бы профилей и разных тегов ни было. false — база запись не приняла: теги у всех остались прежними.
    @discardableResult
    func replaceTags(_ ids: [UUID], with names: [String]) -> Bool {
        guard !ids.isEmpty else { return true }
        let tagIDs = names.map { tag(named: $0).id }
        let list = ids.sqlList
        let done: Void? = try? dbHandle.transaction {
            try dbHandle.run("DELETE FROM profile_tags WHERE profile_id IN (SELECT value FROM json_each(?))", [list])
            for t in tagIDs {
                try dbHandle.run("INSERT OR IGNORE INTO profile_tags(profile_id,tag_id) SELECT value, ? FROM json_each(?)", [t, list])
            }
            try dbHandle.run("DELETE FROM tags WHERE id NOT IN (SELECT tag_id FROM profile_tags)")
        }
        notifyChange()
        return done != nil
    }
}

/// Лист «Сделать как у…»: образец и что перенести.
struct LikeProfileSheet: View {
    let ids: [UUID]
    let model: ProfilesModel
    let close: () -> Void
    @State var like = LikeProfile()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Сделать как у…").sheetTitle()
            ProfileChooser(selected: like.sample) { like.sample = $0 }
            if let p = like.sample.flatMap({ BrowserApp.shared.profiles.profile($0) }) {
                VStack(alignment: .leading, spacing: 8) {
                    row(.group, "Группа", p.groupID.flatMap { ProfileListCache.shared.groupsByID[$0]?.name } ?? String(localized: "Без группы"))
                    row(.tags, "Теги", tags(p.id))
                    row(.stage, "Этап", p.status.isEmpty || p.stageAuto ? String(localized: "Без этапа") : p.status)
                    row(.proxy, "Прокси", BrowserApp.shared.proxies.proxy(p.proxyID)?.display ?? String(localized: "Без прокси"))
                    row(.device, "Устройство", device(p))
                    Divider()
                    row(.sites, "Сайты профиля", String(localized: "сайтов: \(ProfileSites.shared.sites(p.id).count)"))
                    row(.traffic, "Экономия трафика", TrafficSaver.shared.isOn(p.id) ? String(localized: "включена") : String(localized: "выключена"))
                    row(.leak, "Защита от утечек", p.leak.auto ? String(localized: "по прокси") : String(localized: "всегда"))
                    row(.replies, "Быстрые ответы", String(localized: "ответов: \(QuickReplies.list(p.id).count)"))
                }
                if !like.parts.isDisjoint(with: [.proxy, .device]) {
                    Text("С одинаковым прокси или устройством сайту проще связать профили между собой. Рисунок и звук у каждого останутся свои.")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Text("Профилей: \(like.targets(ids).count)").foregroundStyle(.secondary)
                Spacer()
                Button("Отмена", action: close).keyboardShortcut(.cancelAction)
                Button("Применить") { like.apply(to: ids, model: model); close() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(like.sample == nil || like.parts.isEmpty || like.targets(ids).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func row(_ part: LikeProfile.Parts, _ title: LocalizedStringKey, _ value: String) -> some View {
        Toggle(isOn: Binding { like.parts.contains(part) && like.has(part) } set: { on in
            if on { like.parts.insert(part) } else { like.parts.remove(part) }
        }) {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: value).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .disabled(!like.has(part))
    }

    private func tags(_ id: UUID) -> String {
        let names = BrowserApp.shared.profiles.tags(of: id).map(\.name)
        return names.isEmpty ? String(localized: "Без тегов") : names.joined(separator: ", ")
    }

    private func device(_ p: Profile) -> String {
        guard let c = FingerprintConfig.decode(p.fingerprintJSON), c.isActive else { return FingerprintMode.real.title }
        return MacModel.find(c.modelID)?.title ?? c.mode.title
    }

    static func show(_ ids: [UUID], model: ProfilesModel) {
        guard let host = ControlCenter.window, host.attachedSheet == nil, !ids.isEmpty else { return }
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        // Лист держит свой вид, вид — замыкание закрытия: сам лист в нём слабо, иначе закрытый лист не уходит из памяти.
        sheet.contentViewController = NSHostingController(rootView: LikeProfileSheet(ids: ids, model: model) { [weak host, weak sheet] in if let sheet { host?.endSheet(sheet) } })
        host.beginSheet(sheet)
    }
}
