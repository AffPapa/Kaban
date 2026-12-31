// «Временная почта»: что делает раздел. Получить адрес, заметка, срок и продление, удаление с отменой, письма, код и ссылка.
//
// Когда Kaban ходит на сервер:
// — по действию человека (получить адрес, продлить, удалить, открыть письмо);
// — опрос новых писем одним запросом на все адреса: раздел открыт — раз в 15 секунд, закрыт — раз в 5 минут,
//   и только пока есть живые адреса. Адресов нет — запросов нет. Kaban заперт — запросов нет и показывать нечего;
// — при открытии раздела — один запрос списка доменов, без ключа и не чаще раза в 10 минут: без адресов — узнать,
//   запущен ли сервис; с адресами — узнать, до какого дня оплачены домены (меню и «до конца оплаты домена»).
// Ключ установки создаётся только при первом «Получить адрес».
import AppKit
import Foundation

/// Открытое письмо: строка списка и разобранное содержимое для показа.
struct TempOpenedMessage: Equatable {
    var message: TempMessage
    var parsed: MailParsed
    var truncated: Bool
}

/// Всё, что модель берёт у остальной программы; в тестах подменяется.
@MainActor
struct TempMailDeps {
    var secrets: @MainActor () -> SecretStore = { BrowserApp.shared.secrets }
    var now: @MainActor () -> Date = { Date() }
    /// Копирование: код — «скрытым» (история буфера его не хранит), адрес — обычной строкой. Под тестами буфер свой.
    var copy: @MainActor (_ text: String, _ hidden: Bool) -> Void = { text, hidden in
        hidden ? AccountClipboard.copyHidden(text) : AccountClipboard.copyPlain(text)
    }
    var profiles: @MainActor () -> [(id: UUID, title: String)] = {
        BrowserApp.shared.profiles.active.map { (id: $0.id, title: ProfileNameMask.title($0)) }
    }
    /// «В каком профиле открыть ссылку?»
    var askProfile: @MainActor (URL, @escaping @MainActor (UUID?) -> Void) -> Void = { url, done in
        ProfilePicker.ask(title: String(localized: "В каком профиле открыть ссылку?"), detail: url.absoluteString, completion: done)
    }
    /// Ссылка — только в окно профиля: замок, чистая ссылка, запуск профиля и ворота прокси — как у любой внешней ссылки.
    var openInProfile: @MainActor (URL, UUID) -> Void = { LinkInProfile.open($0, profile: $1, rememberSite: false) }
    /// Подтверждение личности (Touch ID или пароль Mac) — как у копии базы.
    var confirmOwner: @MainActor (String) async -> Bool = { await BackupCenter.shared.confirmOwner($0) }

    init() {}
}

@MainActor
final class TempMailModel: ObservableObject {
    /// Модель раздела пульта. Меняется только в тестах (снимки раздела с подставным хранилищем).
    static var shared = TempMailModel()

    enum Service: Equatable { case unknown, ready, notStarted, offline }

    /// Раздел открыт — опрос раз в 15 секунд; закрыт — раз в 5 минут.
    static let openEvery: TimeInterval = 15
    static let closedEvery: TimeInterval = 300
    /// Сколько секунд можно вернуть удалённый адрес.
    var undoWindow: TimeInterval = 5

    let client: TempMailClient
    let store: TempMailStore
    var deps: TempMailDeps
    /// Сам ли раздел заводит таймер опроса. В тестах выключено: опрос зовётся руками, без ожидания.
    private let runsTimer: Bool

    @Published private(set) var service = Service.unknown
    /// Домены со сроком оплаты — как их назвал сервер.
    @Published private(set) var domains: [TempDomain] = []
    /// Адреса для показа: новые сверху, без тех, что ждут удаления.
    @Published private(set) var addresses: [TempAddress] = []
    @Published private(set) var unread: [Int: Int] = [:]
    @Published private(set) var selected: Int?
    @Published private(set) var messages: [TempMessage] = []
    @Published private(set) var opened: TempOpenedMessage?
    @Published private(set) var busy = false
    /// Что не получилось — одной строкой.
    @Published var notice: String?
    /// Отменяем только ожидающие отправки удаления. У каждого адреса остаётся свой срок.
    @Published private var undoIDs: [Int] = []
    var undoable: TempAddress? { undoIDs.last.flatMap { store.address($0) } }
    var canUndoSeveral: Bool { !isLocked && undoIDs.count > 1 }

    // Форма «Получить адрес»
    /// nil — «любой». Пока человек не выбрал сам, стоит домен с самым дальним сроком оплаты.
    @Published var domain: String?
    /// Что в `domain` поставил сам Kaban. Человек выбрал другое — список с сервера его выбор не меняет.
    private var autoDomain: String?
    @Published var ownName = false
    @Published var local = ""
    @Published var note = ""

    private(set) var isOpen = false
    /// Работа, начатая открытием раздела (тесты ждут её конца).
    private(set) var opening: Task<Void, Never>?
    /// Раньше этого времени опроса нет: обычный шаг (15 секунд или 5 минут).
    private(set) var nextPoll = Date.distantPast
    /// Сервер попросил подождать (`Retry-After`): до этого времени опроса нет, даже если раздел открыли заново.
    private(set) var holdUntil = Date.distantPast
    private var hidden: Set<Int> = []
    /// Адреса, удалённые за этот запуск: список с сервера, запрошенный ДО удаления и пришедший после, не возвращает
    /// их в список («воскрешение» удалённого адреса).
    private var removed: Set<Int> = []
    /// Сколько раз всё стиралось («Удалить всё и забыть меня»): ответ, запрошенный до стирания, не применяется.
    private(set) var wipes = 0
    private var pending: [Int: Task<Void, Never>] = [:]
    /// Удаления, оставшиеся от прошлого запуска (отметка `deleteAsked` в файле): скрыты и ждут открытия раздела.
    private var left: Set<Int> = []
    private var leftChecked = false
    /// Удаления, отменённые запиранием: отметку в файле снять, когда Kaban отопрут.
    private var unmark: Set<Int> = []
    private var loop: Task<Void, Never>?
    private var key: String?
    private var domainsAt = Date.distantPast
    private var listAt = Date.distantPast
    private var lockWatch: NSObjectProtocol?

    init(client: TempMailClient = TempMailClient(), store: TempMailStore = TempMailStore(), deps: TempMailDeps = TempMailDeps(), runsTimer: Bool = true) {
        (self.client, self.store, self.deps, self.runsTimer) = (client, store, deps, runsTimer)
        if runsTimer {
            lockWatch = NotificationCenter.watch(.kabanLockChanged) { [weak self] in self?.lockChanged() }
        }
    }

    var now: Date { deps.now() }
    var isLocked: Bool { store.isLocked() }

    // MARK: Домен и его срок

    func domain(named name: String?) -> TempDomain? { name.flatMap { n in domains.first { $0.name == n } } }

    /// Строка у кнопки «Получить адрес»: выбранному домену осталось меньше 90 дней — адрес проживёт меньше.
    var shortDomainNote: String? {
        guard let d = domain(named: domain), d.isShort(now), let until = d.until else { return nil }
        return TempMailWords.shortDomain(until)
    }

    /// Запомнить у адресов срок их доменов. Домена в списке уже нет — остаётся срок, названный раньше.
    private func stampDomainTerms() {
        for a in store.addresses {
            guard let d = domain(named: a.domainName), a.domainUntil != d.until else { continue }
            try? store.update(a.id) { $0.domainUntil = d.until }
        }
    }

    // MARK: Показ

    /// Перечитать с диска. Запертый Kaban — пусто.
    func reload() {
        adoptLeftDeletes()
        let all = store.addresses.filter { !hidden.contains($0.id) }
        addresses = all
        unread = Dictionary(uniqueKeysWithValues: all.map { ($0.id, store.unread(of: $0.id)) })
        if let s = selected, !all.contains(where: { $0.id == s }) { selected = nil }
        if selected == nil { selected = all.first?.id }
        messages = selected.map { store.messages(of: $0) } ?? []
        if let o = opened, !messages.contains(where: { $0.id == o.message.id }) { opened = nil }
        if all.isEmpty { opened = nil }
    }

    func select(_ id: Int) {
        guard selected != id else { return }
        (selected, opened) = (id, nil)
        messages = store.messages(of: id)
    }

    func lockChanged() {
        if isLocked {
            // Запертому Kaban отменить удаление нечем, поэтому неподтверждённые удаления отменяются сами:
            // запрос на сервер не уходит, адреса после отпирания стоят в списке.
            for (id, task) in pending { task.cancel(); hidden.remove(id); unmark.insert(id) }
            pending = [:]
            (notice, undoIDs, opened) = (nil, [], nil)
        } else {
            // Запертое хранилище не пишется: отметки отменённых удалений снимаются, когда Kaban отперли.
            for id in unmark { try? store.update(id) { $0.deleteAsked = nil } }
            unmark = []
        }
        reload()
        schedule()
    }

    /// Есть ли за чем ходить на сервер: живой адрес на незапертом Kaban.
    var hasLiveAddresses: Bool {
        let t = now
        return store.addresses.contains { $0.isLive(t) }
    }

    // MARK: Раздел открыт и закрыт

    func sectionOpened() {
        isOpen = true
        reload()
        opening = Task { await openedWork() }
    }

    func sectionClosed() { isOpen = false }

    /// Что делает открытие раздела: без адресов — узнать, запущен ли сервис; с адресами — сверить сроки и спросить письма.
    func openedWork() async {
        guard !isLocked else { return }
        await finishLeftDeletes()
        if store.addresses.isEmpty {
            if service == .unknown || now.timeIntervalSince(domainsAt) > 600 { await loadDomains() }
            return
        }
        service = .ready
        // Сроки доменов нужны и при адресах (меню, «до конца оплаты домена»): тот же запрос без ключа, не чаще раза в 10 минут.
        if now >= holdUntil, now.timeIntervalSince(domainsAt) > 600 { await loadDomains() }
        if now.timeIntervalSince(listAt) > 60 { await refreshAddresses() }
        nextPoll = min(nextPoll, now)   // открыли раздел — спросить письма сразу, а не ждать остаток пяти минут
        loop?.cancel()
        loop = nil
        if runsTimer { schedule() } else { await pollIfDue() }
    }

    /// Список доменов долгих адресов. Запрос без ключа. Пустой список или «такого адреса нет» — сервис ещё не запущен.
    func loadDomains() async {
        guard !isLocked else { return }
        domainsAt = now
        do {
            let list = try await client.domains()
            domains = list
            if let d = domain, !list.contains(where: { $0.name == d }) { domain = autoDomain }
            if domain == autoDomain {
                autoDomain = TempDomain.best(list)
                domain = autoDomain
            }
            stampDomainTerms()
            if !store.addresses.isEmpty { reload() }
            service = list.isEmpty && store.addresses.isEmpty ? .notStarted : .ready
        } catch let e as TempMailError {
            switch e {
            case .offline: service = store.addresses.isEmpty ? .offline : .ready
            case .tooOften: break
            default: service = store.addresses.isEmpty ? .notStarted : .ready
            }
        } catch {}
    }

    // MARK: Ключ установки

    /// Ключ из Связки ключей; читается, только когда он нужен для запроса.
    private func existingKey() -> String? {
        if let key { return key }
        key = deps.secrets().get(TempMailKey.secretName).flatMap(TempMailKey.parse)
        return key
    }

    // MARK: Получить адрес

    /// Правило имени — то же, что на сервере: отказ виден сразу, без запроса.
    static func isGoodName(_ name: String) -> Bool {
        name.range(of: "^[a-z0-9](?:[a-z0-9]|[._-](?=[a-z0-9])){1,28}[a-z0-9]$", options: .regularExpression) != nil
    }

    @discardableResult
    func getAddress() async -> TempAddress? {
        guard !busy, !isLocked else { return nil }
        let name = ownName ? local.trimmingCharacters(in: .whitespaces).lowercased() : nil
        if let name, !Self.isGoodName(name) { notice = TempMailError.badName.text; return nil }
        busy = true
        defer { busy = false }
        notice = nil
        // Ключ появляется здесь и только здесь: при первом «Получить адрес».
        var fresh = false
        if existingKey() == nil {
            let made = TempMailKey.make()
            guard deps.secrets().set(TempMailKey.secretName, made) else { notice = TempMailError.keyNotSaved.text; return nil }
            (key, fresh) = (made, true)
        }
        guard let key else { return nil }
        do {
            let got = try await client.create(domain: domain, local: name, key: key)
            fresh = false   // адрес на сервере уже есть: ключ нужен, даже если запись на диск не удастся
            var a = TempAddress(got, note: note.trimmingCharacters(in: .whitespacesAndNewlines), now: now)
            a.domainUntil = domain(named: a.domainName)?.until
            try store.put(a)
            (local, note, service) = ("", "", .ready)
            selected = a.id
            opened = nil
            reload()
            schedule()
            return a
        } catch {
            // Сервер владельца не завёл — ключ, созданный для этой попытки, не нужен.
            if fresh, store.addresses.isEmpty { deps.secrets().set(TempMailKey.secretName, nil); self.key = nil }
            fail(error)
            if case TempMailError.notStarted = error, store.addresses.isEmpty { service = .notStarted }
            return nil
        }
    }

    private func fail(_ error: Error) {
        notice = ((error as? TempMailError) ?? .tryAgain).text
        if case TempMailError.tooOften(.requests, let wait) = error { holdUntil = max(holdUntil, now.addingTimeInterval(wait)) }
    }

    // MARK: Заметка и профиль — только на этом Mac

    func setNote(_ id: Int, _ text: String) {
        guard store.address(id)?.note != text else { return }
        do { try store.update(id) { $0.note = text }; reload() } catch { fail(error) }
    }

    func setProfile(_ id: Int, _ profile: UUID?) {
        do { try store.update(id) { $0.profile = profile }; reload() } catch { fail(error) }
    }

    func profileTitle(_ id: UUID?) -> String? { id.flatMap { p in deps.profiles().first { $0.id == p }?.title } }

    // MARK: Срок

    /// Сверить список со сервером: сроки, освобождённые адреса; адреса, которых здесь нет (ключ перенесён с другого Mac), добавить.
    func refreshAddresses() async {
        // Список на диске был повреждён и отложен в сторону — адреса возвращает сервер, даже если здесь сейчас пусто.
        guard !isLocked, !store.addresses.isEmpty || key != nil || store.brokenAside != nil, let key = existingKey() else { return }
        listAt = now
        let asked = wipes
        do {
            try merge(try await client.addresses(key: key), askedAt: asked)
        } catch {
            if isOpen { fail(error) }
        }
    }

    /// Применить список адресов с сервера. `askedAt` — значение `wipes` в момент запроса: пока ждали ответ, человек мог
    /// удалить адрес или стереть всё — такой ответ уже неправда, удалённое по нему не возвращается.
    func merge(_ server: [TempMailAPI.Address], askedAt asked: Int) throws {
        guard asked == wipes, !isLocked else { return }
        do {
            let t = now
            for a in store.addresses {
                if let s = server.first(where: { $0.id == a.id }) {
                    let fresh = TempAddress(s, now: t)
                    try store.update(a.id) {
                        ($0.expiresAt, $0.graceUntil, $0.extendAfter, $0.released) = (fresh.expiresAt, fresh.graceUntil, fresh.extendAfter, false)
                        $0.lastMessageAt = fresh.lastMessageAt ?? $0.lastMessageAt
                    }
                } else if !a.released {
                    try store.update(a.id) { $0.released = true }
                }
            }
            for s in server where store.address(s.id) == nil && !removed.contains(s.id) { try store.put(TempAddress(s, now: t)) }
            stampDomainTerms()
            reload()
        }
    }

    func extend(_ id: Int) async {
        guard !isLocked else { return }
        // Адрес уже живёт до конца оплаты домена: сервер откажет — говорим сразу, без запроса.
        if store.address(id)?.endsWithDomain == true { notice = TempMailError.domainExpiring.text; return }
        // Ключа в Связке нет (её чистили, копия без ключа): кнопка не молчит, а говорит, что делать.
        guard let key = existingKey() else { notice = TempMailError.unauthorized.text; return }
        notice = nil
        do {
            let got = try await client.extend(id, key: key)
            try store.update(id) {
                $0.expiresAt = got.expiresAt
                $0.graceUntil = got.graceUntil ?? got.expiresAt.addingTimeInterval(14 * 86_400)
                $0.extendAfter = got.extendAfter ?? got.expiresAt.addingTimeInterval(-30 * 86_400)
            }
            reload()
            schedule()
        } catch {
            if case TempMailError.tooEarly(let after?) = error { try? store.update(id) { $0.extendAfter = after } }
            // Сервер сказал «упёрся в срок домена», а срока домена здесь не знали — запомнить, чтобы кнопка больше не звала.
            if case TempMailError.domainExpiring = error { try? store.update(id) { if !$0.endsWithDomain { $0.domainUntil = $0.expiresAt } } }
            fail(error)
            reload()
        }
    }

    // MARK: Удаление с отменой

    /// Убрать адрес из списка. На сервер запрос уйдёт, только когда истечёт время отмены.
    func delete(_ id: Int) {
        guard !isLocked, store.address(id) != nil, !hidden.contains(id) else { return }
        hidden.insert(id)
        undoIDs.append(id)
        try? store.update(id) { $0.deleteAsked = now }   // выйдут из Kaban раньше срока отмены — удаление доведётся после запуска
        reload()
        let wait = undoWindow
        pending[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            await self?.commitDelete(id)
        }
    }

    func undoDelete(_ id: Int) {
        guard !isLocked, let task = pending.removeValue(forKey: id) else { return }
        task.cancel()
        hidden.remove(id)
        undoIDs.removeAll { $0 == id }
        try? store.update(id) { $0.deleteAsked = nil }
        reload()
    }

    /// Удаления, не доведённые прошлым запуском (вышли из Kaban, пока шло время отмены): такие адреса в список не
    /// возвращаются. Смотрится один раз за запуск, на незапертом Kaban; сети здесь нет.
    private func adoptLeftDeletes() {
        guard !leftChecked, !isLocked else { return }
        leftChecked = true
        left = Set(store.addresses.filter { $0.deleteAsked != nil }.map(\.id)).subtracting(pending.keys).subtracting(unmark)
        hidden.formUnion(left)
    }

    /// Довести удаления прошлого запуска: запрос на сервер и стирание здесь — при открытии раздела, вместе с остальной
    /// его работой с сетью. Сервер не ответил — адрес, как и при обычном удалении, возвращается в список.
    func finishLeftDeletes() async {
        adoptLeftDeletes()
        let ids = left
        left = []
        for id in ids.sorted() { await commitDelete(id) }
    }

    func undoRecentDeletes() {
        guard !isLocked else { return }
        for id in undoIDs {
            pending.removeValue(forKey: id)?.cancel()
            hidden.remove(id)
            try? store.update(id) { $0.deleteAsked = nil }
        }
        undoIDs.removeAll()
        reload()
    }

    /// Время отмены истекло: удалить на сервере и здесь. Сервер не ответил — адрес возвращается в список.
    func commitDelete(_ id: Int) async {
        guard hidden.contains(id) else { return }
        pending[id] = nil
        undoIDs.removeAll { $0 == id }
        do {
            if let a = store.address(id), !a.released, let key = existingKey() {
                do { try await client.delete(address: id, key: key) } catch TempMailError.notFound {}
            }
            try store.remove(id)
            removed.insert(id)
        } catch {
            try? store.update(id) { $0.deleteAsked = nil }   // адрес возвращается в список — и после перезапуска тоже
            fail(error)
        }
        hidden.remove(id)
        reload()
    }

    /// «Удалить всё и забыть меня»: сервер стирает владельца, адреса и письма; здесь — файлы и ключ. Нет связи — ничего не стёрто.
    @discardableResult
    func forgetMe() async -> Bool {
        guard !isLocked else { return false }
        for t in pending.values { t.cancel() }
        (pending, hidden, undoIDs) = ([:], [], [])
        do {
            if let key = existingKey() {
                do { try await client.forget(key: key) } catch TempMailError.unauthorized {}
            }
            wipes += 1   // ответы сервера, запрошенные до стирания, больше не применяются
            try store.wipe()
        } catch {
            fail(error)
            reload()
            return false
        }
        deps.secrets().set(TempMailKey.secretName, nil)
        key = nil
        loop?.cancel()
        loop = nil
        (notice, opened, selected, service) = (nil, nil, nil, .unknown)
        (nextPoll, holdUntil) = (.distantPast, .distantPast)
        reload()
        return true
    }

    // MARK: Ключ переноса

    /// Показать ключ — только после подтверждения личности. nil — не подтверждено или ключа ещё нет.
    func transferKey() async -> String? {
        guard !isLocked, !store.addresses.isEmpty || deps.secrets().get(TempMailKey.secretName) != nil else { return nil }
        guard await deps.confirmOwner(String(localized: "показать ключ переноса временной почты")) else { return nil }
        return existingKey()
    }

    var hasKey: Bool { key != nil || !store.addresses.isEmpty }

    /// Ввести ключ с другого Mac: адреса этого ключа появятся в списке. Только пока своих адресов здесь нет.
    @discardableResult
    func adoptKey(_ text: String) async -> Bool {
        guard !isLocked else { return false }
        guard store.addresses.isEmpty else { notice = String(localized: "Сначала удалите адреса этого Mac: у одной установки один ключ."); return false }
        guard let entered = TempMailKey.parse(text) else { notice = String(localized: "Ключ переноса — это 64 знака: цифры и буквы от a до f."); return false }
        do {
            let server = try await client.addresses(key: entered)
            guard deps.secrets().set(TempMailKey.secretName, entered) else { throw TempMailError.keyNotSaved }
            key = entered
            try store.resetLastMessage()
            let t = now
            for s in server.reversed() { try store.put(TempAddress(s, now: t)) }
            stampDomainTerms()
            (notice, service) = (nil, .ready)
            reload()
            schedule()
            return true
        } catch {
            fail(error)
            return false
        }
    }

    // MARK: Опрос новых писем

    /// Один шаг опроса, если пора. Возвращает, ушёл ли запрос.
    @discardableResult
    func pollIfDue() async -> Bool {
        let t = now
        guard !isLocked, hasLiveAddresses, t >= nextPoll, t >= holdUntil, let key = existingKey() else { return false }
        nextPoll = t.addingTimeInterval(isOpen ? Self.openEvery : Self.closedEvery)
        do {
            let asked = wipes
            let got = try await client.messages(after: store.lastMessageID, key: key)
            guard asked == wipes, !isLocked else { return true }
            try ingest(got)
            if service == .offline { service = .ready }
        } catch TempMailError.tooOften(_, let wait) {
            holdUntil = now.addingTimeInterval(wait)   // сервер попросил подождать — ждём, сколько сказал
        } catch TempMailError.unauthorized {
            if isOpen { notice = TempMailError.unauthorized.text }
            nextPoll = now.addingTimeInterval(Self.closedEvery)
        } catch {}   // нет связи или сервер занят: молча до следующего шага
        return true
    }

    private func ingest(_ got: [TempMailAPI.Message]) throws {
        guard !got.isEmpty else { return }
        let known = Set(store.addresses.map(\.id))
        let new = got.map(TempMessage.init).filter { known.contains($0.addressID) }
        try store.add(new)
        // Письма адресов, которых здесь нет, пропускаются, но номер последнего принятого всё равно сдвигается.
        if let top = got.map(\.id).max() { try store.bump(top) }
        for m in new {
            let code = m.code ?? MailCodeFinder.find(subject: m.subject, plain: nil, html: nil).code
            try store.update(m.addressID) {
                $0.lastMessageAt = m.receivedAt
                if let code { $0.lastCode = code }
            }
        }
        reload()
    }

    /// Завести таймер опроса. Живых адресов нет или Kaban заперт — таймера нет.
    private func schedule() {
        guard runsTimer, loop == nil, hasLiveAddresses else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = self?.waitForNextPoll() else { self?.loop = nil; return }
                try? await Task.sleep(for: .seconds(wait))
                if Task.isCancelled { return }
                await self?.pollIfDue()
            }
        }
    }

    private func waitForNextPoll() -> TimeInterval? {
        hasLiveAddresses ? max(1, max(nextPoll, holdUntil).timeIntervalSince(now)) : nil
    }

    /// Тихий опрос раз в 5 минут, если адреса уже есть. При запуске программы НЕ зовётся: запросы идут с адреса сети
    /// этого Mac, и первый из них уходит только после того, как человек открыл раздел (`sectionOpened` → `openedWork`).
    func start() { schedule() }

    // MARK: Письмо

    static func sender(_ from: String) -> MailAddress {
        let t = from.trimmingCharacters(in: .whitespaces)
        guard t.hasSuffix(">"), let open = t.lastIndex(of: "<") else { return MailAddress(address: t) }
        let name = t[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        return MailAddress(name: name, address: String(t[t.index(after: open)..<t.index(before: t.endIndex)]))
    }

    private func show(_ m: TempMessage, _ body: TempMessageBody) -> MailFound {
        let auto = MailCodeFinder.find(subject: m.subject, plain: body.text, html: body.html)
        let found = MailFound(code: m.code ?? auto.code, link: m.link.flatMap(MailCodeFinder.webURL) ?? auto.link)
        let to = store.address(m.addressID).map { [MailAddress(address: $0.address)] } ?? []
        let parsed = MailParsed(from: Self.sender(m.from), to: to, subject: m.subject, date: m.receivedAt, text: body.text, html: body.html,
                                attachments: body.attachments.map { MailAttachment(name: $0.name, size: $0.size) }, found: found)
        var shown = m
        shown.unread = false
        opened = TempOpenedMessage(message: shown, parsed: parsed, truncated: body.truncated)
        return found
    }

    /// Открыть письмо: тело — из кэша, а если его там нет — с сервера (сервер при этом снимает отметку «новое»).
    /// Номер последнего запроса тела: ответ на более старый запрос не показывается.
    private var openTurn = 0

    func open(_ m: TempMessage) async {
        guard !isLocked else { return }
        notice = nil
        do {
            var body = store.body(m)
            let cached = body != nil
            if body == nil {
                guard let key = existingKey() else { throw TempMailError.unauthorized }
                openTurn += 1
                let turn = openTurn
                let full = try await client.message(m.id, address: m.addressID, key: key)
                guard turn == openTurn, !isLocked else { return }
                body = TempMessageBody(text: full.text, html: full.html, attachments: full.attachments ?? [], truncated: full.truncated ?? false)
            }
            guard let body else { return }
            let found = show(m, body)
            try store.open(m, body: cached ? nil : body, found: found.code)
            if let code = found.code, store.messages(of: m.addressID).first(where: { $0.code != nil })?.id == m.id {
                try store.update(m.addressID) { $0.lastCode = code }
            }
            reload()
        } catch {
            fail(error)
        }
    }

    func closeMessage() { opened = nil }

    func delete(message m: TempMessage) async {
        guard !isLocked, let key = existingKey() else { return }
        do {
            do { try await client.delete(message: m.id, address: m.addressID, key: key) } catch TempMailError.notFound {}
            try store.remove(message: m)
            if opened?.message.id == m.id { opened = nil }
            reload()
        } catch {
            fail(error)
        }
    }

    // MARK: Копирование и ссылка

    func copyAddress(_ a: TempAddress) { deps.copy(a.address, false) }
    func copyCode(_ code: String) { deps.copy(code, true) }

    /// Ссылка из письма — только в окно профиля: привязанного к адресу, а без привязки — по вопросу «в каком профиле».
    /// В системном браузере не открывается никогда.
    func openLink(_ url: URL, address id: Int) {
        guard !isLocked, MailCodeFinder.webURL(url.absoluteString) != nil else { return }
        if let p = store.address(id)?.profile, deps.profiles().contains(where: { $0.id == p }) { return deps.openInProfile(url, p) }
        let open = deps.openInProfile
        deps.askProfile(url) { chosen in
            if let chosen { open(url, chosen) }
        }
    }
}
