// Почта, экран (ML5): все слова раздела в одном месте. Английские пары — `docs/redesign/переводы/ML5.strings`.
// Файл собран из таблицы; новое слово — сюда и парой в файл переводов.
import Foundation

enum MailWords {
    static var addBoxHelp: String { String(localized: "Добавить почтовый ящик") }
    static var address: String { String(localized: "Адрес") }
    static var allowDirect: String { String(localized: "Разрешить напрямую, с моего адреса сети") }
    static var alwaysImportant: String { String(localized: "Всегда важное") }
    static var attachments: String { String(localized: "Есть вложения") }
    static var back: String { String(localized: "Назад") }
    static var backHelp: String { String(localized: "Вернуться к списку писем") }
    static var badAddress: String { String(localized: "Это не похоже на адрес почты.") }
    static var bindByName: String { String(localized: "По имени профиля из строки") }
    static var bindDirect: String { String(localized: "Напрямую, без профиля") }
    static var bodyFailed: String { String(localized: "Текст письма не удалось получить. Проверьте ящик и попробуйте ещё раз.") }
    static var bodyFailedTitle: String { String(localized: "Письмо не открылось") }
    static var brokenFileName: String { String(localized: "Сломанные ящики") }
    static var bulkAdded: String { String(localized: "Добавлен") }
    static var bulkAnother: String { String(localized: "Другой список") }
    static var bulkBinding: String { String(localized: "Привязка") }
    static var bulkChecking: String { String(localized: "Проверяется") }
    static var bulkFile: String { String(localized: "Из файла…") }
    static var bulkIntro: String { String(localized: "Вставьте список, по одному ящику в строке: «адрес:пароль», «адрес:пароль:сервер:порт» или «адрес;пароль;профиль». Разделители — двоеточие, точка с запятой, вертикальная черта или табуляция.") }
    static var bulkNotSaved: String { String(localized: "Вставленный текст нигде не сохраняется") }
    static var bulkParse: String { String(localized: "Разобрать") }
    static var bulkReady: String { String(localized: "Готов к проверке") }
    static var bulkRepeat: String { String(localized: "Проверить остальные") }
    static var bulkResult: String { String(localized: "Итог") }
    static var bulkRetry: String { String(localized: "Повторить") }
    static var bulkStands: String { String(localized: "Добавлен, стоит") }
    static var bulkStart: String { String(localized: "Проверить и добавить") }
    static var checkAll: String { String(localized: "Проверить все") }
    static var checkAndAdd: String { String(localized: "Проверить и добавить") }
    static var checkAndSave: String { String(localized: "Проверить и сохранить") }
    static var checkButton: String { String(localized: "Проверить") }
    static var checkNow: String { String(localized: "Проверить сейчас") }
    static var checkTooSoon: String { String(localized: "Подождите минуту: частые попытки входа блокируют ящик.") }
    static var checking: String { String(localized: "Проверка") }
    static var choiceNote: String { String(localized: "Выберите профиль — ящик пойдёт через его прокси — или «Без профиля».") }
    static var chooseBinding: String { String(localized: "Выберите привязку") }
    static var chooseProfile: String { String(localized: "Выберите профиль") }
    static var clearBodies: String { String(localized: "Очистить скачанные письма") }
    static var clearNote: String { String(localized: "Сотрутся только тексты писем на этом Mac. Список писем и ящики останутся, на сервере ничего не изменится; текст скачается заново, когда вы откроете письмо.") }
    static var clearQuestion: String { String(localized: "Очистить скачанные письма?") }
    static var clearSearch: String { String(localized: "Очистить поиск") }
    static var close: String { String(localized: "Закрыть") }
    static var confirmAddress: String { String(localized: "Подтвердить адрес") }
    static var changedWhileChecking: String { String(localized: "Данные изменились, пока шла проверка. Запустите проверку ещё раз.") }
    static var codeTitle: String { String(localized: "Код для входа") }
    static var copied: String { String(localized: "Скопировано") }
    static var copy: String { String(localized: "Скопировать") }
    static var copyCodeHelp: String { String(localized: "Скопировать код (клавиша C)") }
    static var density: String { String(localized: "Плотность") }
    static var directNote: String { String(localized: "Сервер почты увидит ваш настоящий адрес сети, а не адрес прокси. Включайте, только если этот ящик не нужно прятать.") }
    static var directNoteProfile: String { String(localized: "У этого профиля нет прокси. Сервер почты увидит ваш настоящий адрес сети. Без этого разрешения ящик стоит.") }
    static var diskNote: String { String(localized: "Письма лежат на этом Mac в папке данных Kaban и хранятся 30 дней.") }
    static var duplicateBox: String { String(localized: "Такой ящик уже добавлен.") }
    static var exportList: String { String(localized: "Выгрузить список…") }
    static var factBackup: String { String(localized: "Почта не входит в копию базы: ящики и письма после возврата из копии нужно добавить заново.") }
    static var factMonth: String { String(localized: "Загружаются письма за последние 30 дней из «Входящих» и «Спама».") }
    static var factReadOnly: String { String(localized: "Только чтение: на сервере ничего не меняется — письма не удаляются и не отмечаются прочитанными.") }
    static var findBox: String { String(localized: "Найти ящик") }
    static var findMail: String { String(localized: "Поиск писем") }
    static var fixButton: String { String(localized: "Исправить…") }
    static var fixRow: String { String(localized: "Поправить") }
    static var groupBox: String { String(localized: "По ящику") }
    static var groupDay: String { String(localized: "По дням") }
    static var groupNone: String { String(localized: "Нет") }
    static var grouping: String { String(localized: "Группировка") }
    static var guideNote: String { String(localized: "Страница откроется в окне этого профиля, через его прокси.") }
    static var guideNoteAsk: String { String(localized: "Kaban спросит, в каком профиле открыть страницу.") }
    static var hideImages: String { String(localized: "Скрыть картинки") }
    static var imagesAlways: String { String(localized: "Всегда для этого отправителя") }
    static var imagesHiddenDirect: String { String(localized: "Картинки не загружены. У этого ящика нет прокси: картинки загрузятся с вашего адреса.") }
    static var imagesHiddenProxy: String { String(localized: "Картинки не загружены. Они загрузятся через прокси профиля.") }
    static var imagesOff: String { String(localized: "Картинки выключены: у ящика нет прокси и нет разрешения ходить напрямую.") }
    static var imagesShownDirect: String { String(localized: "Картинки загружены с вашего адреса.") }
    static var imagesShownProxy: String { String(localized: "Картинки загружены через прокси профиля.") }
    static var inSpam: String { String(localized: "в «Спаме»") }
    static var keepPassword: String { String(localized: "Оставить прежний") }
    static var laterService: String { String(localized: "Outlook и Hotmail появятся позже: им нужен другой способ входа.") }
    static var lookNote: String { String(localized: "Запоминается для этого вида отдельно.") }
    static var manual: String { String(localized: "Вручную") }
    static var markImportant: String { String(localized: "Отметить важным") }
    static var markRead: String { String(localized: "Отметить прочитанным") }
    static var markUnread: String { String(localized: "Отметить непрочитанным") }
    static var needAddress: String { String(localized: "Введите адрес ящика.") }
    static var needChoice: String { String(localized: "Выберите профиль или «Без профиля».") }
    static var needPassword: String { String(localized: "Введите пароль.") }
    static var needServer: String { String(localized: "Введите сервер почты.") }
    static var noBroken: String { String(localized: "Сломанных ящиков нет") }
    static var noCodes: String { String(localized: "Кодов за последний час нет") }
    static var noCodesNote: String { String(localized: "Письма с кодами подтверждения появятся здесь сразу, как придут.") }
    static var noMail: String { String(localized: "Писем нет") }
    static var noMailFiltered: String { String(localized: "Под этот фильтр ничего не подошло.") }
    static var noMailNote: String { String(localized: "Письма за последние 30 дней появятся после проверки ящика.") }
    static var noProfile: String { String(localized: "Без профиля") }
    static var noSubject: String { String(localized: "(без темы)") }
    static var oneLine: String { String(localized: "Одна строка") }
    static var openInProfileAsk: String { String(localized: "Открыть в профиле…") }
    static var openLinkInProfile: String { String(localized: "Открыть ссылку в профиле") }
    static var partBox: String { String(localized: "Метка ящика") }
    static var partPreview: String { String(localized: "Начало текста") }
    static var partTime: String { String(localized: "Время") }
    static var password: String { String(localized: "Пароль") }
    static var passwordHidden: String { String(localized: "Пароль скрыт") }
    static var pickMessage: String { String(localized: "Выберите письмо") }
    static var portFixed: String { String(localized: "порт 993, шифрование") }
    static var profileField: String { String(localized: "Профиль") }
    static var profileMissing: String { String(localized: "В строке нет имени профиля.") }
    static var removeBox: String { String(localized: "Удалить ящик") }
    static var removeBoxAsk: String { String(localized: "Удалить ящик…") }
    static var removeNote: String { String(localized: "Ящик, его пароль и скачанные письма сотрутся с этого Mac. На сервере ничего не изменится.") }
    static var roundNote: String { String(localized: "Как часто Kaban обходит ящики за новыми письмами.") }
    static var routeDirect: String { String(localized: "Напрямую, с вашего адреса сети") }
    static var routeDirectShort: String { String(localized: "напрямую") }
    static var routeProxy: String { String(localized: "Через прокси профиля") }
    static var routeStopped: String { String(localized: "Стоит: нет прокси и нет разрешения ходить напрямую") }
    static var rowParts: String { String(localized: "В строке видно") }
    static var saveAnyway: String { String(localized: "Добавить без проверки") }
    static var saveAnywayHelp: String { String(localized: "Ящик сохранится и попадёт в «Ящики с ошибкой» с этой причиной") }
    static var saveAsk: String { String(localized: "Сохранить…") }
    static var saveBoxFailed: String { String(localized: "Не удалось сохранить ящик. Проверьте, не заперт ли Kaban и есть ли место на диске.") }
    static var saveFailed: String { String(localized: "Не удалось сохранить") }
    static var saveHelp: String { String(localized: "Сохранить письмо в файл .eml как пришло") }
    static var saveHere: String { String(localized: "Сохранить сюда") }
    static var saveStanding: String { String(localized: "Сохранить") }
    static var saveToFolder: String { String(localized: "Сохранить в папку…") }
    static var saved: String { String(localized: "Сохранено") }
    static var server: String { String(localized: "Сервер") }
    static var settings: String { String(localized: "Настройки почты") }
    static var showImages: String { String(localized: "Показать картинки") }
    static var sortBox: String { String(localized: "По ящику") }
    static var sortDate: String { String(localized: "По дате") }
    static var sortSender: String { String(localized: "По отправителю") }
    static var sorting: String { String(localized: "Сортировка") }
    static var twoLines: String { String(localized: "Подробно") }
    static var unknownBox: String { String(localized: "Ящик удалён") }
    static var unknownService: String { String(localized: "Kaban не знает этот сервис. Введите сервер почты — он указан в справке вашей почты как «сервер IMAP».") }
    static var unmarkImportant: String { String(localized: "Снять отметку «важное»") }
    static var waitCode: String { String(localized: "Жду код") }
    static var willStand: String { String(localized: "Ящик сохранится, но стоять будет до тех пор, пока у него не появится прокси или разрешение ходить напрямую.") }

    // MARK: Вид по образцу Desk (N6)

    static var paneTitle: String { String(localized: "Почта") }
    static var allBoxes: String { String(localized: "Все ящики") }
    static var pickBoxHelp: String { String(localized: "Выбрать ящик или профиль") }
    static var allOfProfile: String { String(localized: "все ящики профиля") }
    static var checkMail: String { String(localized: "Проверить") }
    static var checkMailHelp: String { String(localized: "Проверить новые письма в выбранных ящиках") }
    static var boxButton: String { String(localized: "Ящик") }
    static var addBoxMenu: String { String(localized: "Добавить ящик…") }
    static var addBulkMenu: String { String(localized: "Добавить ящики списком…") }
    static var moreActions: String { String(localized: "Другие действия") }
    static var withAttachments: String { String(localized: "С вложениями") }
    static var withAttachmentsHelp: String { String(localized: "Только письма с вложениями") }
    static var filters: String { String(localized: "Фильтры") }
    static var filtersHelp: String { String(localized: "Сузить список: непрочитанные, с кодом, со ссылкой, важные, спам") }
    static var resetFilters: String { String(localized: "Сбросить фильтры") }
    static var resetSearch: String { String(localized: "Сбросить поиск") }
    static var nothingFound: String { String(localized: "Ничего не найдено") }
    static var lockedTitle: String { String(localized: "Kaban заперт") }
    static var lockedNote: String { String(localized: "Почта появится после того, как вы отопрёте Kaban.") }
    static var unlock: String { String(localized: "Отпереть") }
    static var previous: String { String(localized: "Предыдущее письмо") }
    static var next: String { String(localized: "Следующее письмо") }
    static var boxTrouble: String { String(localized: "Ящик не работает") }
    static var allViewTab: String { String(localized: "Все письма") }
    static var listLabel: String { String(localized: "Список писем") }
    static var sortHelp: String { String(localized: "Сортировка и вид списка") }
    static var noMailInBox: String { String(localized: "Писем пока нет") }
    static func lettersCount(_ count: Int, more: Bool) -> String {
        more ? String(localized: "Писем · \(count)+") : String(localized: "Писем · \(count)")
    }
    static func place(_ index: Int, of count: Int) -> String { String(localized: "\(index) из \(count)") }
    static func profileScope(_ name: String) -> String { String(localized: "Профиль «\(name)»") }
    static func troubleLine(_ address: String, _ reason: String) -> String { String(localized: "\(address): \(reason)") }

    // MARK: Слова с подстановками

    static func title(_ source: MailSource) -> String {
        switch source {
        case .view(.codes): String(localized: "Коды")
        case .view(.all): String(localized: "Все письма")
        case .view(.important): String(localized: "Важное")
        case .view(.unread): String(localized: "Непрочитанные")
        case .broken: String(localized: "Ящики с ошибкой")
        case .box: String(localized: "Ящик")
        }
    }

    static func panelTitle(_ kind: MailPanelKind) -> String {
        switch kind {
        case .add: String(localized: "Добавить ящик")
        case .fix: String(localized: "Исправить ящик")
        case .bulk: String(localized: "Добавить ящики списком")
        case .settings: String(localized: "Настройки почты")
        }
    }

    static func quick(_ q: MailQuick) -> String {
        switch q {
        case .unread: String(localized: "Непрочитанные")
        case .code: String(localized: "С кодом")
        case .link: String(localized: "Со ссылкой")
        case .important: String(localized: "Важные")
        case .spam: String(localized: "Спам")
        }
    }

    static func state(_ state: MailBoxState) -> String {
        switch state {
        case .unchecked: String(localized: "Ещё не проверялся")
        case .working: String(localized: "Работает")
        case .loginFailed: String(localized: "Сервер не принял вход")
        case .offline: String(localized: "Нет связи с сервером")
        case .proxyDown: String(localized: "Прокси профиля не отвечает")
        case .stopped: String(localized: "Остановлен")
        }
    }

    /// Причина отказа коротко. Подробную подсказку «как исправить» даёт двигатель (`MailEngine.hint`).
    static func reason(_ reason: MailError.Reason) -> String {
        switch reason {
        case .needsAppPassword: String(localized: "Нужен пароль приложения, а не обычный пароль.")
        case .imapDisabled: String(localized: "В настройках ящика выключен доступ почтовых программ.")
        case .wrongPassword: String(localized: "Сервер не принял адрес или пароль.")
        case .serverUnreachable: String(localized: "Сервер не отвечает на порту 993.")
        case .proxyUnreachable: String(localized: "Прокси профиля не отвечает. Напрямую ящик не идёт.")
        case .directNotAllowed: String(localized: "Ящик стоит: нет прокси и нет разрешения ходить напрямую.")
        case .certificate: String(localized: "Сертификат сервера не прошёл проверку.")
        case .tooManyAttempts: String(localized: "Слишком много попыток входа — подождите.")
        case .locked: String(localized: "Kaban заперт.")
        case .parseFailed: String(localized: "Ответ сервера не удалось разобрать.")
        case .other: String(localized: "Не получилось. Попробуйте ещё раз позже.")
        }
    }

    static func step(_ step: MailCheckStep) -> String {
        switch step {
        case .server: String(localized: "Сервер найден")
        case .encryption: String(localized: "Шифрование")
        case .login: String(localized: "Вход")
        case .folders: String(localized: "Папки")
        case .messages: String(localized: "Письма")
        }
    }

    static func round(_ minutes: Int) -> String {
        minutes == 0 ? String(localized: "Только вручную") : String(localized: "Каждые \(minutes) мин")
    }

    static func profile(_ name: String) -> String { String(localized: "профиль «\(name)»") }
    static func openInProfile(_ name: String) -> String { String(localized: "Открыть в профиле «\(name)»") }
    static func viaProxy(_ name: String) -> String { String(localized: "Ящик пойдёт через прокси профиля «\(name)»") }
    static func guideOpen(_ page: String, profile: String) -> String { String(localized: "Открыть «\(page)» в профиле «\(profile)»") }
    static func guideOpenAsk(_ page: String) -> String { String(localized: "Открыть «\(page)» в профиле…") }
    static func serverFound(_ host: String) -> String { String(localized: "Сервер \(host), порт 993") }
    static func codeIs(_ code: String) -> String { String(localized: "Код \(code)") }
    static func copyCode(_ code: String) -> String { String(localized: "Скопировать код \(code)") }
    static func selected(_ count: Int) -> String { String(localized: "Выбрано писем: \(count)") }
    static func cutNote(_ count: Int) -> String { String(localized: "Показано писем: \(count). Чтобы найти более старые, уточните поиск или фильтр.") }
    static func attachmentsCount(_ count: Int) -> String { String(localized: "Вложения: \(count)") }
    static func attachment(_ name: String, size: Int) -> String {
        String(localized: "\(name) — \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))")
    }
    static func senderAlwaysImportant(_ sender: String) -> String { String(localized: "Всегда важное: \(sender)") }
    static func removeQuestion(_ address: String) -> String { String(localized: "Удалить ящик \(address)?") }
    static func profileNotFound(_ name: String) -> String { String(localized: "Профиль «\(name)» не найден.") }
    static func bindAll(_ name: String) -> String { String(localized: "Всем — профиль «\(name)»") }
    static func savedMany(_ saved: Int, failed: Int) -> String {
        failed == 0 ? String(localized: "Сохранено писем: \(saved)") : String(localized: "Сохранено писем: \(saved), не удалось: \(failed)")
    }
    static func bulkSummary(rows: Int, added: Int, stands: Int, failed: Int) -> String {
        String(localized: "Строк: \(rows) · добавлено: \(added) · стоит: \(stands) · с ошибкой: \(failed)")
    }
    static func rowLabel(_ h: MailHeader) -> String { String(localized: "Письмо от \(h.from.shown): \(h.subject)") }

    // MARK: Даты

    /// Время в строке списка: сегодня — часы и минуты, иначе — день и месяц.
    static func time(_ date: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(date, inSameDayAs: now) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.day().month(.abbreviated))
    }

    static func fullDate(_ date: Date) -> String { date.formatted(date: .long, time: .shortened) }

    /// Заголовок группы «по дням».
    static func day(_ day: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(day, inSameDayAs: now) { return String(localized: "Сегодня") }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: y) { return String(localized: "Вчера") }
        return day.formatted(.dateTime.day().month(.wide).weekday(.wide))
    }
}
