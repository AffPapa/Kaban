// Загрузки: ход, отмена, имя файла, место; список переживает перезапуск (таблица `settings`). Показывает его `UI/Library.swift`.
import AppKit
import WebKit

@MainActor
final class DownloadItem: NSObject, Identifiable {
    let id = UUID()
    /// После «Повторить» — новая, строка в списке та же. У строки из прошлого запуска загрузки нет, пока не нажали «Повторить».
    fileprivate(set) var download: WKDownload?
    let profileName: String
    var fileURL: URL?
    var filename = ""
    var sourceURL: URL?
    var progress: Double = 0
    var state: State = .running
    var errorText = ""
    /// Когда строка появилась: по этому времени очистка истории «за час» и «за сегодня» убирает её из списка.
    /// nil — строка прежней версии, времени нет: такую убирает любая очистка истории профиля.
    var addedAt: Date? = Date()
    fileprivate var observer: NSKeyValueObservation?
    /// С чего продолжить после обрыва или отмены: WebKit отдаёт это, если сайт умеет докачку.
    fileprivate(set) var resumeData: Data?
    /// Идёт докачка с места обрыва.
    fileprivate var continuing = false
    /// Недокачанный файл, каким мы его оставили: по этой записи видно, что с тех пор его никто не трогал.
    fileprivate var leftover: NSDictionary?
    /// Куда движок пишет, пока файл не готов: своя папка Kaban рядом с местом назначения (`DownloadPart`). Под настоящим
    /// именем (`fileURL`) файл появляется только целым. nil — папку создать не удалось: движок пишет прямо под настоящим
    /// именем, и такой файл Kaban не удаляет никогда.
    fileprivate(set) var part: DownloadPart?
    /// Номер файла в своей папке, каким его увидели первый раз после того, как движок начал писать: подменён — не наш.
    fileprivate var fileNumber: UInt64?
    /// Строка вернулась после сбоя программы, и недокачанное до сих пор лежит в своей папке Kaban (`part`): его не
    /// убирает ни запуск, ни выход — только человек («Продолжить», «Удалить кусок», «Очистить список»).
    fileprivate(set) var crashed = false
    /// Номер попытки: ответ движка на прошлый «Повторить» не должен подменить нынешнюю загрузку.
    fileprivate var attempt = 0
    enum State { case running, paused, done, failed, cancelled }
    /// Сайт обещал докачку (заголовки ответа); nil — ответа ещё не было. По нему предупреждаем до нажатия «Пауза».
    fileprivate(set) var canContinue: Bool?
    /// Чей профиль качает: вкладку закрыли — продолжим через другую вкладку этого же профиля.
    var ref: ProfileRef?
    /// Файл получен не простым запросом адреса (отправка формы): после перезапуска запроса уже нет, а один адрес
    /// отдал бы другую страницу — такую строку прошлого запуска не повторяем. Само содержимое формы не хранится.
    fileprivate(set) var formRequest = false
    /// Частная сессия строки закончилась (её окна закрыты): строка уйдёт из списка, как только перестанет качаться.
    fileprivate var sessionOver = false

    init(download: WKDownload, profileName: String) {
        self.download = download
        self.profileName = profileName
        sourceURL = download.originalRequest?.url
        formRequest = DownloadItem.isForm(download.originalRequest)
    }

    /// Запрос нельзя повторить по одному адресу: метод не GET или у запроса есть тело.
    nonisolated static func isForm(_ request: URLRequest?) -> Bool {
        guard let request else { return false }
        return (request.httpMethod ?? "GET").uppercased() != "GET" || request.httpBody != nil || request.httpBodyStream != nil
    }

    /// Строка из прошлого запуска.
    fileprivate init(_ r: DownloadRecord, profileName: String, ref: ProfileRef?) {
        self.profileName = profileName
        self.ref = ref
        filename = r.name
        fileURL = r.path.map { URL(fileURLWithPath: $0) }
        sourceURL = r.source.flatMap(URL.init(string:))
        addedAt = r.at
        formRequest = r.form == true
        switch r.state {
        case .done: state = .done; progress = 1
        case .cancelled: state = .cancelled
        case .failed: state = .failed; errorText = r.error ?? ""
        case .unfinished: state = .failed; errorText = DownloadManager.interruptedText
        }
        super.init()
        if let p = r.part {
            adopt(p)
            // Папки, о которой говорила строка, больше нет (или она не наша) — слова о ней не повторяем.
            if state != .done, !crashed { errorText = DownloadManager.interruptedText }
        }
        if formRequest, state != .done, !crashed { errorText = DownloadManager.formText }
    }

    /// Строка прошлого запуска помнит свою папку: программа закрылась, не убрав её. Папки нет или она уже не та —
    /// говорить не о чем. Пустую свою папку убираем сразу. Целый файл, который не удалось перенести, лежит в ней —
    /// строка ведёт туда. Недокачанное остаётся до решения человека, и строка называет папку; удалить его Kaban
    /// сможет, только если и папка, и файл — те самые, что записаны (тогда запоминается `leftover`).
    private func adopt(_ p: DownloadRecord.Piece) {
        let dir = URL(fileURLWithPath: p.dir, isDirectory: true)
        let found = DownloadPart(dir: dir, file: dir.appendingPathComponent(p.name), dirNumber: p.dirNumber)
        guard found.isIntact, !found.removeIfEmpty() else { return }
        if state == .done {
            if FileManager.default.fileExists(atPath: found.file.path) { part = found }
            return
        }
        part = found
        crashed = true
        state = .failed
        let now = DownloadManager.stamp(found.file)
        // Прошлый запуск записал, каким оставил кусок (размер и время правки). Сейчас он другой — файл с тех пор
        // правил человек (номер на диске при правке на месте тот же): он уже не наш, Kaban его не удалит.
        let edited = p.size != nil && (now?[FileAttributeKey.size] as? NSNumber)?.int64Value != p.size
            || p.modified != nil && (now?[FileAttributeKey.modificationDate] as? Date)?.timeIntervalSince1970 != p.modified
        if let n = p.fileNumber, DownloadPart.number(found.file, .typeRegular) == n, !edited {
            fileNumber = n
            leftover = now
            errorText = DownloadManager.pieceText(found)
        } else {
            errorText = DownloadManager.strayText(found)
        }
    }

    /// Целый файл остался в своей папке Kaban: перенести его под настоящее имя не вышло.
    var unmoved: Bool { state == .done && part != nil }

    /// Что написано под именем готового файла.
    var doneText: String { part.flatMap { unmoved ? DownloadManager.unmovedText($0) : nil } ?? String(localized: "Готово") }

    /// Папка Kaban с недокачанным, о которой говорит строка, прерванная сбоем: её показывает «Показать в Finder».
    var pieceFolder: URL? { crashed ? part?.dir : nil }

    /// «Удалить кусок» доступно: кусок доказанно свой (папка и файл — те, что в записи).
    var canRemovePiece: Bool { crashed && leftover != nil }

    /// Что о строке помнить между запусками; nil — не помнить (частное окно).
    var record: DownloadRecord? {
        if ref?.isPrivate == true { return nil }
        let kept: DownloadRecord.State = switch state {
        case .running, .paused: .unfinished
        case .done: .done
        case .failed: .failed
        case .cancelled: .cancelled
        }
        return DownloadRecord(name: filename, path: fileURL?.path, source: sourceURL?.absoluteString, profile: ref?.profileID,
                              owner: ref?.profileID == nil ? profileName : nil, chat: ref?.workChatID,
                              state: kept, error: errorText.isEmpty ? nil : errorText, at: addedAt,
                              part: part.map { .init(dir: $0.dir.path, name: $0.file.lastPathComponent, dirNumber: $0.dirNumber, fileNumber: fileNumber,
                                                     size: (leftover?[FileAttributeKey.size] as? NSNumber)?.int64Value,
                                                     modified: (leftover?[FileAttributeKey.modificationDate] as? Date)?.timeIntervalSince1970) },
                              form: formRequest ? true : nil)
    }

    /// Страница, через которую продолжать: у неё должны быть прокси и куки того же профиля.
    @MainActor var page: WKWebView? {
        if let own = download?.webView, DownloadItem.mayLoad(own) { return own }
        return ref.flatMap(DownloadManager.openPage)
    }

    /// Через эту страницу можно ходить в сеть: её вкладка не стоит за воротами прокси и не отключена от сети.
    /// Иначе «Продолжить» пошло бы через вкладку, которой сеть сейчас запрещена.
    @MainActor static func mayLoad(_ page: WKWebView) -> Bool {
        guard let tab = (page as? KabanWebView)?.tab else { return true }
        return !tab.isClosed && tab.context.gate == nil && !tab.context.isUnavailable
    }

    /// Повторить или продолжить можно, пока у профиля открыта хоть одна страница.
    @MainActor var canRetry: Bool {
        // Запрос формы жив, пока жива сама загрузка этого запуска (`startOver` берёт его оттуда).
        if formRequest, download?.originalRequest == nil { return false }
        return [.failed, .cancelled, .paused].contains(state) && sourceURL != nil && page != nil
    }

    /// Что написано под именем файла на паузе. Продолжить не с чего — говорим прямо.
    @MainActor var pausedText: String {
        if page == nil { return String(localized: "На паузе. Чтобы продолжить, откройте профиль") }
        return resumeData == nil ? String(localized: "На паузе. Сайт не умеет продолжать — загрузка начнётся заново") : String(localized: "На паузе")
    }

    /// Подсказка кнопки «Пауза».
    var pauseHint: String {
        canContinue == false ? String(localized: "Пауза. Этот сайт не умеет продолжать: загрузка начнётся заново") : String(localized: "Поставить на паузу")
    }
}

/// Строка списка загрузок, как она лежит в `settings` между запусками. Имя профиля не пишем — только его номер в базе:
/// профиль переименуют или удалят, а список не должен помнить старое.
struct DownloadRecord: Codable, Equatable {
    enum State: String, Codable { case done, failed, cancelled, unfinished }
    var name: String
    var path: String?
    var source: String?
    var profile: UUID?
    /// Чей файл, если это не профиль (рабочий чат).
    var owner: String?
    /// Вид владельца «общая страница панели» и её номер: после перезапуска «Повторить» идёт через эту страницу —
    /// её хранилище и её путь в сеть. У строк профилей и у строк прежней версии нет.
    var chat: UUID?
    var state: State
    var error: String?
    /// Когда строка появилась (секунды); у строк прежней версии нет.
    var at: Date?
    /// Своя папка Kaban, пока она занята: в ней недокачанный кусок или целый файл, который не удалось перенести.
    /// По этой записи после сбоя программы строка знает, где лежит недокачанное, и что из этого создал Kaban.
    var part: Piece?
    /// Файл получен отправкой формы: по одному адресу его не повторить. nil — обычный запрос (и записи прежних версий).
    var form: Bool?

    struct Piece: Codable, Equatable {
        var dir: String
        var name: String
        /// Номер папки на диске, какой её создал Kaban.
        var dirNumber: UInt64
        /// Номер файла, каким его увидели первый раз; nil — движок ещё не писал, файл своим не считается.
        var fileNumber: UInt64?
        /// Размер и время правки куска, каким его оставил Kaban (остановка или первый запуск после сбоя); nil — не снят.
        /// По ним следующий запуск видит, что файл правили между запусками.
        var size: Int64?
        var modified: Double?
    }
}

/// Загрузки (WKDownload) — в папку «Загрузки» (право files.downloads.read-write).
@MainActor
final class DownloadManager: NSObject, WKDownloadDelegate {
    private(set) var items: [DownloadItem] = []
    var onChange: (() -> Void)?
    /// Куда качать. Проверки подставляют свою папку: «Загрузки» песочницы — это настоящие «Загрузки» человека.
    var directory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    /// «Раскладывать загрузки по профилям» и имя папки профиля. Подменяются в проверках.
    var byProfile: () -> Bool = { BrowserApp.shared.settings.downloadsByProfile }
    var ownerFolder: (DownloadItem) -> String = { it in
        let id = it.ref?.profileID
        let number = id.flatMap { ProfileListCache.shared.number($0) }
        // Имя папки совпало с папкой другого профиля («a/b» и «a_b», «Кабинет» и «кабинет») — к имени добавляется номер.
        let others = id == nil ? [] : BrowserApp.shared.profiles.profiles.filter { $0.id != id }.map(\.name)
        return DownloadManager.ownerFolder(name: it.profileName, hidden: id != nil && ProfileNameMask.isOn, number: number,
                                           tail: id.map { String($0.uuidString.prefix(4)) }, others: others)
    }
    /// Открыто столько профилей, что WebKit уже не создаёт файлы.
    var storesRunOut: () -> Bool = { BrowserApp.shared.registry.budgetUsed >= StoreBudget.threshold }
    /// Сколько ждать, пока WebKit начнёт повтор: он может не ответить вовсе, и строка висела бы «качается».
    var startTimeout: TimeInterval = 30
    /// Сколько файлов потеряется при выходе.
    var unfinishedCount: Int { items.filter { $0.state == .running || $0.state == .paused }.count }
    var runningCount: Int { items.filter { $0.state == .running }.count }
    /// Открытая страница профиля, через которую можно качать. Подменяется в проверках.
    static var openPage: (ProfileRef) -> WKWebView? = { ref in
        // Загрузку страницы панели продолжает сама страница: её хранилище и её путь в сеть, а не вкладка профиля.
        if let id = ref.workChatID { return WorkChatsModel.shared.tab(id).flatMap { $0.isHibernated || $0.context.isUnavailable ? nil : $0.webViewIfLoaded } }
        return BrowserApp.shared.windows.controllers.filter { $0.ref == ref }.flatMap(\.tabs)
            .first { $0.context.gate == nil && !$0.context.isUnavailable && $0.webViewIfLoaded != nil }?.webViewIfLoaded
    }
    /// Где список лежит между запусками. Есть только у загрузок самой программы (`restore`).
    private var store: AppDatabase?
    static let listKey = "downloads.list"
    static let keptRows = 200
    /// Часы строк списка. Подменяются в проверках.
    static var now: () -> Date = { Date() }
    /// Файл был ответом на отправку формы: повторить по адресу нельзя — пришла бы другая страница.
    nonisolated static var formText: String {
        String(localized: "Прервана при выходе из Kaban. Файл был ответом на отправку формы — получите его на сайте заново.")
    }
    nonisolated static var interruptedText: String {
        String(localized: "Прервана при выходе из Kaban. Чтобы скачать заново, откройте профиль и нажмите «Повторить».")
    }
    /// Готовый файл не перенесли: папка загрузки или файл в ней — не те, что создал Kaban.
    nonisolated static var swappedText: String {
        String(localized: "Файл не перенесён: папку загрузки Kaban или файл в ней подменили. Kaban ничего не тронул. Нажмите «Повторить».")
    }
    /// Целый файл остался в своей папке Kaban.
    nonisolated static func unmovedText(_ part: DownloadPart) -> String {
        String(localized: "Файл скачан, но не перенесён: лежит в папке «\(part.dir.lastPathComponent)»")
    }
    /// После сбоя программы: кусок свой, его можно удалить или скачать файл заново.
    nonisolated static func pieceText(_ part: DownloadPart) -> String {
        String(localized: "Kaban закрылся, не докачав файл. Кусок лежит в папке «\(part.dir.lastPathComponent)». Чтобы скачать файл заново, откройте профиль и нажмите «Продолжить»; кусок можно удалить.")
    }
    /// После сбоя программы: что лежит в папке, не доказано — Kaban не удаляет.
    nonisolated static func strayText(_ part: DownloadPart) -> String {
        String(localized: "Kaban закрылся, не докачав файл. В папке «\(part.dir.lastPathComponent)» осталось недокачанное — Kaban его не удаляет, проверьте папку в Finder.")
    }

    /// Вернуть список прошлого запуска и дальше записывать его в `db`. Сами загрузки не продолжаются: что не докачалось —
    /// «прервана», с «Повторить». `profileName` — имя живого профиля; профиль удалён — его строк в списке нет.
    /// `panelPage` — есть ли ещё такая общая страница панели: есть — строка снова знает свою страницу, и «Повторить»
    /// идёт через неё (`openPage`); нет — строка остаётся с одним названием, качать её не через что.
    func restore(from db: AppDatabase, panelPage: (UUID) -> Bool = { WorkChatsModel.shared.store.chat($0) != nil }, profileName: (UUID) -> String?) {
        store = db
        let saved: [DownloadRecord] = db.json(Self.listKey) ?? []
        items += saved.compactMap { r in
            if let id = r.profile { return profileName(id).map { DownloadItem(r, profileName: $0, ref: .persistent(id)) } }
            return DownloadItem(r, profileName: r.owner ?? "", ref: r.chat.flatMap { panelPage($0) ? .workChat($0) : nil })
        }
        changed()
    }

    /// Строка сменила состояние: записать список и перерисовать. Ход загрузки сюда не ходит — он только перерисовывает.
    private func changed() {
        // Частная сессия закрыта: её строка уходит, как только перестала качаться (файл остаётся).
        items.removeAll { $0.sessionOver && $0.state != .running }
        if let store {
            // Предел — для обычных строк. Строка, чей кусок после сбоя ждёт решения человека, записывается всегда:
            // иначе папка осталась бы на диске, а сведения о ней пропали.
            let rows = items.filter { $0.ref?.isPrivate != true }.enumerated()
                .compactMap { n, it in n < Self.keptRows || it.crashed ? it.record : nil }
            store.setJSON(Self.listKey, rows.isEmpty ? nil : rows)
        }
        onChange?()
    }

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.quitting() }
        }
    }

    func add(_ download: WKDownload, profileName: String, ref: ProfileRef? = nil) {
        let item = DownloadItem(download: download, profileName: profileName)
        item.ref = ref
        items.insert(item, at: 0)
        attach(download, to: item)
        DownloadsPanel.shared.showIfNeeded()
    }

    private func attach(_ download: WKDownload, to item: DownloadItem) {
        guard item.state == .running else { download.cancel { _ in }; return }   // отменили раньше, чем повтор начался
        item.download = download
        download.delegate = self
        item.observer = download.progress.observe(\.fractionCompleted) { [weak self, weak item] p, _ in
            let v = p.fractionCompleted
            MainActor.assumeIsolated {
                item?.progress = v
                // Запоминаем файл, пока его точно никто не подменил, — и сразу в запись списка: после сбоя программы
                // по ней видно, какой кусок создал Kaban.
                if let item, item.fileNumber == nil, self?.isOwn(item) == true { self?.changed() } else { self?.onChange?() }
            }
        }
        onChange?()
    }

    /// Повторить в той же строке: с места обрыва, если есть с чего, иначе — сначала, тем же запросом.
    func retry(_ it: DownloadItem) {
        guard it.canRetry, let wv = it.page, let url = it.sourceURL else { return }
        it.state = .running
        it.errorText = ""
        // Новая попытка — новая запись истории: очистка «за последний час» должна убрать и её.
        if it.addedAt != nil { it.addedAt = Self.now() }
        changed()
        // Продолжать можно только в свой нетронутый кусок: его нет или он уже не тот, каким остался, — движок писал бы
        // в файл, который создала не эта загрузка, и перенос такой файл не взял бы (`settle`). Тогда качаем сначала,
        // в новую папку; что лежит в прежней — остаётся, как лежало.
        let untouched = it.part.map { p in it.leftover.map { p.isIntact && Self.stamp(p.file) == $0 } ?? false } ?? true
        if let data = it.resumeData, untouched {
            it.resumeData = nil   // не подойдёт (файл на сайте сменился) — следующий повтор начнёт сначала
            it.continuing = true
            wv.resumeDownload(fromResumeData: data, completionHandler: started(it))
        } else {
            startOver(it, in: wv, url: url)
        }
    }

    private func startOver(_ it: DownloadItem, in page: WKWebView, url: URL) {
        it.continuing = false
        it.progress = 0
        dropPiece(it)   // иначе целый файл лёг бы рядом с обрывком под именем «… 2»
        page.startDownload(using: it.download?.originalRequest ?? URLRequest(url: url), completionHandler: started(it))
    }

    /// Чем ответить движку, когда он начнёт повтор. Не начал за `startTimeout` — строка показывает ошибку, и «Повторить» снова доступно.
    func started(_ it: DownloadItem) -> @MainActor @Sendable (WKDownload) -> Void {
        it.attempt += 1
        let n = it.attempt, old = it.download
        DispatchQueue.main.asyncAfter(deadline: .now() + startTimeout) { [weak self, weak it] in
            MainActor.assumeIsolated {
                guard let it, it.attempt == n, it.download === old, it.state == .running else { return }
                it.attempt += 1   // ответит позже — эта загрузка уже не нужна
                it.continuing = false
                it.state = .failed
                it.errorText = String(localized: "Загрузка не началась. Попробуйте ещё раз.")
                self?.changed()
            }
        }
        return { [weak self] d in if it.attempt == n { self?.attach(d, to: it) } else { d.cancel { _ in } } }
    }

    /// Размер, время правки и номер файла на диске.
    fileprivate static func stamp(_ url: URL) -> NSDictionary? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return [FileAttributeKey.size: a[.size] ?? 0, .modificationDate: a[.modificationDate] ?? 0, .systemFileNumber: a[.systemFileNumber] ?? 0] as NSDictionary
    }

    /// Доказано, что недокачанный файл создала эта загрузка. Всё сразу: он лежит в папке, которую Kaban создал сам и
    /// больше никому не называл, папка та же самая; он под именем, названным движку; движок сообщил, что уже пишет
    /// (байты получены), — до этого файл своим не считается; и это тот же файл, что увидели первый раз. Время создания
    /// ничего не доказывает и не спрашивается. Не доказано — файл не наш, и Kaban его не тронет.
    private func isOwn(_ it: DownloadItem) -> Bool {
        guard let part = it.part, part.isIntact, let n = DownloadPart.number(part.file, .typeRegular) else { return false }
        if let known = it.fileNumber { return known == n }
        guard let wrote = it.download?.progress.completedUnitCount, wrote > 0 else { return false }
        it.fileNumber = n
        return true
    }

    /// Недокачанный файл, каким он остался после остановки; не наш файл не запоминаем — и потом не тронем.
    private func piece(_ it: DownloadItem) -> NSDictionary? { isOwn(it) ? it.part.flatMap { Self.stamp($0.file) } : nil }

    /// Убрать свой недокачанный кусок вместе с его папкой. Удаляется только файл в своей папке Kaban, про который
    /// доказано, что он наш (`isOwn`), и который с остановки никто не менял; папка — только пустая. Всё остальное
    /// остаётся лежать: под настоящим именем файла Kaban не удаляет ничего. Продолжать после этого не с чего —
    /// «Повторить» качает сначала.
    @discardableResult private func dropPiece(_ it: DownloadItem) -> Bool {
        defer { it.leftover = nil; it.resumeData = nil; it.crashed = false }
        guard it.state != .done, let part = it.part else { return false }
        it.part = nil
        it.fileNumber = nil
        var removed = false
        if let was = it.leftover, part.isIntact, Self.stamp(part.file) == was { removed = unlink(part.file.path) == 0 }
        part.removeIfEmpty()
        return removed
    }

    /// Имена готовых файлов, занятые другими загрузками: под ними ещё ничего не лежит, но они обещаны.
    private func reserved(except it: DownloadItem?) -> Set<String> {
        Set(items.filter { ($0.state == .running || $0.state == .paused) && $0 !== it }.compactMap(\.fileURL?.path))
    }

    /// Файл докачан: он переезжает из своей папки под настоящее имя. Переезжает только свой файл: папка — та самая,
    /// что создал Kaban, файл в ней — обычный файл и тот же, что увидели, когда движок начал писать. Иначе — false:
    /// ничего не перенесено и не тронуто. Чужой файл не затирается: имя за время загрузки заняли — берётся следующее
    /// свободное («… 2»). Перенести не вышло — целый файл остаётся в своей папке, и строка говорит об этом (`unmoved`).
    private func settle(_ it: DownloadItem) -> Bool {
        guard let part = it.part, let wanted = it.fileURL else { return true }
        it.leftover = nil
        guard part.isIntact, let n = DownloadPart.number(part.file, .typeRegular), it.fileNumber.map({ $0 == n }) ?? true else {
            it.part = nil   // не наше: больше не трогаем
            it.fileNumber = nil
            return false
        }
        let taken = reserved(except: it)
        for _ in 0..<100 {
            let to = Self.uniqueURL(in: wanted.deletingLastPathComponent(), name: wanted.lastPathComponent, taken: taken)
            switch DownloadPart.move(part.file, to: to) {
            case .taken: continue
            case .done:
                it.part = nil
                it.fileURL = to
                it.filename = to.lastPathComponent
                part.removeIfEmpty()
                return true
            case .failed:
                NSLog("Kaban: готовый файл остался в папке загрузки — перенос не удался (%d)", errno)
                it.fileURL = part.file   // `part` остаётся: строка называет папку, где лежит целый файл
                return true
            }
        }
        it.fileURL = part.file
        return true
    }

    /// «Удалить кусок» у строки, прерванной сбоем программы. Удаляется только доказанно свой кусок и только пустая
    /// папка (`dropPiece`); кусок с тех пор изменили или в папке есть что-то ещё — она остаётся, и строка это говорит.
    func removePiece(_ it: DownloadItem) {
        guard it.canRemovePiece, let part = it.part else { return }
        dropPiece(it)
        if part.isIntact {
            it.part = part
            it.crashed = true
            it.errorText = Self.strayText(part)
        } else {
            it.errorText = Self.interruptedText
        }
        changed()
    }

    /// Выход из программы обрывает загрузки, а продолжить после запуска нельзя: свои куски убираем сразу.
    /// Кусок, оставшийся после сбоя программы, ждёт решения человека и при выходе.
    func quitting() {
        for it in items where it.state != .done && !it.crashed {
            if it.state == .running {
                it.leftover = piece(it)   // ответа движка на отмену уже не дождаться
                it.download?.cancel { _ in }
                it.state = .failed
                it.errorText = Self.interruptedText
            }
            dropPiece(it)
        }
        changed()
    }

    private func item(_ d: WKDownload) -> DownloadItem? { items.first { $0.download === d } }

    /// Движок спрашивает, куда писать. Называем ему не имя готового файла, а место в своей папке (`DownloadPart`):
    /// под настоящим именем файл появится целым (`settle`), а недокачанное лежит там, где его создал и учёл Kaban.
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let it = item(download)
        let folder = folder(for: it)
        // Имя соседней загрузки тоже занято, хотя её файла под этим именем ещё нет.
        let dest = Self.uniqueURL(in: folder, name: Self.safeName(suggestedFilename), taken: reserved(except: it))
        guard let it else { return dest }
        it.part?.removeIfEmpty()   // место прошлой попытки: с куском внутри оно остаётся лежать
        it.part = DownloadPart.make(in: folder, name: dest.lastPathComponent)
        it.fileURL = dest
        it.fileNumber = nil
        it.leftover = nil
        it.filename = dest.lastPathComponent
        it.canContinue = Self.canContinue(response)
        changed()
        return it.part?.file ?? dest
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let it = item(download) else { return }
        guard settle(it) else {
            it.state = .failed
            it.errorText = Self.swappedText
            it.resumeData = nil
            return changed()
        }
        it.state = .done
        it.progress = 1
        if let f = it.fileURL { NSWorkspace.shared.noteFileSystemChanged(f.path) }
        changed()
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        guard let it = item(download) else { return }
        // Продолжить не с чего: обрывок пропал или система его не отдаёт — качаем заново сами, без второго «Повторить».
        if it.continuing, [NSURLErrorCannotCreateFile, NSURLErrorCannotOpenFile].contains((error as NSError).code),
           let page = download.webView, let url = it.sourceURL {
            return startOver(it, in: page, url: url)
        }
        it.continuing = false
        it.leftover = piece(it)
        it.state = (error as NSError).code == NSURLErrorCancelled ? .cancelled : .failed
        let noFile = (error as NSError).code == NSURLErrorCannotCreateFile
        it.errorText = noFile && storesRunOut() ? StoreBudget.downloadFailed : ErrorWords.say(error, at: "загрузка", Self.failureText)
        it.resumeData = resumeData
        if it.state == .cancelled { dropPiece(it) }
        // Движок файла не создал: своя пустая папка не остаётся лежать в «Загрузках» до очистки списка.
        if it.leftover == nil, let part = it.part, part.removeIfEmpty() { it.part = nil }
        if it.state == .failed, let ref = it.ref { Self.checkProxyAfterFailure(ref, error: error as NSError) }
        changed()
    }

    /// Загрузка оборвалась ошибкой связи: это повод проверить прокси профиля, как при ошибке страницы (приём из
    /// Kaban Desk). Прокси не отвечает — ворота закроются, и человек увидит «Прокси не работает», а не только
    /// «сайт прервал загрузку». true — проверка запущена.
    @discardableResult
    static func checkProxyAfterFailure(_ ref: ProfileRef, error: NSError) -> Bool {
        guard ErrorPage.blamesProxy(error) else { return false }
        guard let tab = BrowserApp.shared.windows.controllers.filter({ $0.ref == ref }).flatMap(\.tabs)
            .first(where: { $0.context.gate == nil && !$0.context.isUnavailable }) else { return false }
        return ProxyGate.shared.pageFailed(tab)
    }

    /// Почему загрузка не удалась и что нажать. Кнопка в строке одна — «Повторить».
    nonisolated static func failureText(_ kind: ErrorWords.Kind) -> String {
        switch kind {
        case .dropped, .badAnswer: String(localized: "Сайт прервал загрузку. Нажмите «Повторить».")
        case .timeout: String(localized: "Сайт перестал отвечать. Нажмите «Повторить».")
        case .offline: String(localized: "Нет подключения к интернету. Когда сеть вернётся, нажмите «Повторить».")
        case .unreachable: String(localized: "Не удалось подключиться к сайту. Проверьте сеть и прокси и нажмите «Повторить».")
        case .noSpace: String(localized: "Нет места на диске. Освободите место и нажмите «Повторить».")
        case .noAccess: String(localized: "Нет доступа к папке загрузок. Проверьте её в Finder и нажмите «Повторить».")
        case .missing: String(localized: "Папка загрузок не найдена. Проверьте её в Finder и нажмите «Повторить».")
        case .readOnly: String(localized: "Диск с папкой загрузок только для чтения — файл не записать.")
        case .fileFailed: String(localized: "Не удалось записать файл. Нажмите «Повторить».")
        case .unknown: String(localized: "Загрузка не удалась. Нажмите «Повторить».")
        case .noHost, .insecure, .cancelled: ErrorWords.text(kind)
        }
    }

    /// Докачка возможна, если сайт отдаёт файл кусками и помечает его версию (иначе WebKit не продолжит).
    static func canContinue(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        let ranges = http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() ?? ""
        return ranges.contains("bytes") && (http.value(forHTTPHeaderField: "ETag") ?? http.value(forHTTPHeaderField: "Last-Modified")) != nil
    }

    /// Пауза — тот же обрыв, но с данными для продолжения; «Продолжить» — это `retry`.
    func pause(_ it: DownloadItem) { stop(it, as: .paused) }

    func cancel(_ it: DownloadItem) {
        if it.state == .paused { it.state = .cancelled; dropPiece(it); changed() } else { stop(it, as: .cancelled) }
    }

    private func stop(_ it: DownloadItem, as state: DownloadItem.State) {
        guard let asked = it.download else {
            // Строка прошлого запуска после «Повторить»: движок ещё не вернул загрузку, отменять у него нечего.
            // Номер попытки меняется — загрузка, которую он вернёт позже, будет отменена (`started`).
            guard it.state == .running else { return }
            it.attempt += 1
            it.continuing = false
            it.state = state
            if state == .cancelled { dropPiece(it) }
            changed()
            return
        }
        asked.cancel { [weak self] data in
            MainActor.assumeIsolated {
                guard it.state == .running else { return }   // успела докачаться
                guard it.download === asked else { self?.stop(it, as: state); return }   // это уже новая загрузка из «Повторить»
                it.state = state
                it.continuing = false
                it.leftover = self?.piece(it)
                it.resumeData = data
                if state == .cancelled { self?.dropPiece(it) }
                self?.changed()
            }
        }
    }
    /// Убрать из списка всё, что не качается. Готовые файлы остаются, недокачанные куски — нет.
    func clearFinished() {
        for it in items where it.state == .failed || it.state == .cancelled { dropPiece(it) }
        items.removeAll { $0.state != .running && $0.state != .paused }
        changed()
    }

    /// Профили удалены: их строки уходят из списка сразу, а не после перезапуска. Идущая загрузка обрывается, свой
    /// недокачанный кусок убирается; готовые файлы остаются на диске.
    func forget(profiles ids: Set<UUID>) {
        let gone = items.filter { $0.ref?.profileID.map(ids.contains) == true }
        guard !gone.isEmpty else { return }
        for it in gone where it.state != .done {
            if it.state == .running {
                it.leftover = piece(it)   // ответа движка на отмену не ждём: строки уже не будет
                it.download?.cancel { _ in }
                it.state = .cancelled
            }
            dropPiece(it)
        }
        items.removeAll { it in gone.contains { $0 === it } }
        changed()
    }

    /// Последнее частное окно сессии закрыто: её строки уходят из общего списка — в них имя файла и адрес источника.
    /// Готовые файлы остаются. Пауза обрывается (продолжить не через что), свой кусок убирается. Идущая загрузка
    /// докачивается, и её строка уходит сама (`changed`).
    func endPrivateSession(_ sid: UUID) {
        let mine = items.filter { $0.ref == .privateSession(sid) }
        guard !mine.isEmpty else { return }
        for it in mine {
            it.sessionOver = true
            if it.state == .paused { it.state = .cancelled }
            if it.state == .failed || it.state == .cancelled { dropPiece(it) }
        }
        changed()
    }

    /// История профиля очищена (за час, за сегодня или вся): строки списка загрузок профиля за тот же срок уходят —
    /// в них путь файла и адрес источника. Файлы остаются; идущие и стоящие на паузе загрузки не трогаем.
    func forget(profile id: UUID, since: Date?) {
        let goes: (DownloadItem) -> Bool = { it in
            guard it.ref?.profileID == id, it.state != .running, it.state != .paused else { return false }
            guard let since, let at = it.addedAt else { return true }
            return at >= since
        }
        guard items.contains(where: goes) else { return }
        // Кусок, оставшийся после сбоя программы, ждёт решения человека: очистка истории убирает строку, а файл не трогает.
        for it in items where goes(it) && it.state != .done && !it.crashed { dropPiece(it) }
        items.removeAll(where: goes)
        changed()
    }

    /// Куда класть файл: «Загрузки» или, если просили раскладывать, «Загрузки/Kaban/<профиль>». Папка не создалась — общие «Загрузки».
    func folder(for it: DownloadItem?) -> URL {
        guard byProfile(), let it else { return directory }
        let dir = directory.appendingPathComponent("Kaban", isDirectory: true).appendingPathComponent(ownerFolder(it), isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            NSLog("Kaban: папка загрузок профиля — %@", ErrorWords.raw(error))
            return directory
        }
    }

    /// Имя папки профиля. Имя скрыто («Скрывать имя профиля в окне») — папка называется номером профиля.
    /// `shared` — очищенное имя совпало с папкой другого профиля: добавляется короткий хвост из номера профиля
    /// («Кабинет (37)»), а если номера нет — из начала его номера в базе (`tail`). Файлы разных профилей не лежат вместе.
    nonisolated static func ownerFolder(name: String, hidden: Bool, number: Int?, shared: Bool = false, tail: String? = nil) -> String {
        if hidden { return number.map(String.init) ?? String(localized: "Профиль") }
        let base = folderName(name)
        guard shared, let mark = number.map(String.init) ?? tail else { return base }
        return "\(base) (\(mark))"
    }

    /// Имя папки профиля среди остальных профилей (`others` — их имена). Имя с номером само может совпасть с именем
    /// третьего профиля («Кабинет» №3 и профиль «Кабинет (3)») — тогда к номеру добавляется хвост из номера в базе.
    nonisolated static func ownerFolder(name: String, hidden: Bool, number: Int?, tail: String?, others: [String]) -> String {
        let taken = Set(others.map { folderName($0).lowercased() })
        let out = ownerFolder(name: name, hidden: hidden, number: number, shared: taken.contains(folderName(name).lowercased()), tail: tail)
        guard !hidden, taken.contains(out.lowercased()), let tail else { return out }
        return "\(folderName(name)) (\(number.map { "\($0)-" } ?? "")\(tail))"
    }

    /// Имя профиля как имя папки: без знаков, недопустимых в путях, без точек и пробелов по краям, не длиннее 100 знаков.
    nonisolated static func folderName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let edges = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "._"))
        var name = s.components(separatedBy: bad).joined(separator: "_").trimmingCharacters(in: edges)
        if name.count > 100 { name = String(name.prefix(100)).trimmingCharacters(in: edges) }
        return name.isEmpty ? String(localized: "Профиль") : name
    }

    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>\0")
        let cleaned = s.components(separatedBy: bad).joined(separator: "_").trimmingCharacters(in: .whitespaces)
        let name = cleaned.isEmpty || cleaned.hasPrefix(".") ? "download" + cleaned : cleaned
        // Имя длиннее 255 знаков диск не примет — загрузка упала бы. Запас — на « 2» при совпадении имён.
        guard name.utf16.count > 240 else { return name }
        let ext = (name as NSString).pathExtension
        let tail = ext.isEmpty || ext.utf16.count > 20 ? "" : "." + ext
        var base = String(name.dropLast(tail.count))
        while base.utf16.count + tail.utf16.count > 240 { base.removeLast() }
        return base + tail
    }

    static func uniqueURL(in dir: URL, name: String, taken: Set<String> = []) -> URL {
        var url = dir.appendingPathComponent(name)
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while taken.contains(url.path) || FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }
}

/// Место недокачанного файла: папка «Загрузка Kaban XXXXXXXX» рядом с местом назначения (в «Загрузках» или в папке
/// профиля — диск тот же, готовый файл переносится мгновенно). Папку создаёт сам Kaban: `mkdir` поверх чужой не создаст,
/// имя случайное, номер папки на диске запоминается. Только здесь Kaban и удаляет недокачанное.
/// После сбоя программы папка остаётся на виду в «Загрузках», а её место записано в строке списка
/// (`DownloadRecord.Piece`): после перезапуска пустую Kaban убирает сам, о занятой говорит строка загрузки.
struct DownloadPart {
    let dir: URL
    let file: URL
    let dirNumber: UInt64

    static func make(in folder: URL, name: String) -> DownloadPart? {
        for _ in 0..<5 {
            let dir = folder.appendingPathComponent("\(String(localized: "Загрузка Kaban")) \(UUID().uuidString.prefix(8))", isDirectory: true)
            if mkdir(dir.path, 0o700) != 0 {
                if errno == EEXIST { continue }
                return nil
            }
            return number(dir, .typeDirectory).map { DownloadPart(dir: dir, file: dir.appendingPathComponent(name), dirNumber: $0) }
        }
        return nil
    }

    /// Номер на диске, если по этому пути лежит именно такое (обычный файл или папка, а не ссылка на что-то ещё).
    static func number(_ url: URL, _ type: FileAttributeType) -> UInt64? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path), a[.type] as? FileAttributeType == type else { return nil }
        return (a[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    /// Папка на месте и та самая, что создал Kaban.
    var isIntact: Bool { Self.number(dir, .typeDirectory) == dirNumber }

    /// Убрать свою папку, когда в ней ничего не осталось. `rmdir` непустую не удалит: чужой файл внутри цел.
    @discardableResult func removeIfEmpty() -> Bool { isIntact && rmdir(dir.path) == 0 }

    enum Moved { case done, taken, failed }

    /// Перенести файл под новое имя, не затирая того, что там лежит: занято — `taken`.
    static func move(_ from: URL, to: URL) -> Moved {
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 { return .done }
        if errno == EEXIST { return .taken }
        // Диск не умеет «перенести, не затирая»: жёсткая ссылка тоже не ляжет поверх готового файла.
        if link(from.path, to.path) == 0 { unlink(from.path); return .done }
        return errno == EEXIST ? .taken : .failed
    }
}
