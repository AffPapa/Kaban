// Почта: проверка ящика по шагам (ничего не сохраняет) и таблица «причина отказа + служба → как исправить».
import Foundation

enum MailCheck {
    /// Итог проверки: ошибка (или её нет) и сервер, на котором проверка прошла (важен, когда сервер искали пробой).
    struct Outcome: Sendable {
        var error: MailError?
        var host: String?
    }

    /// Проверка «сервер найден → шифрование → вход → папки → письма». Соединение — только через `connect`, то есть по правилу
    /// пути ящика: прокси профиля или согласие «напрямую». Сервер не задан — берётся из таблицы, а незнакомый домен
    /// пробуется как `imap.<домен>` и `mail.<домен>` тем же путём. Ничего не пишет ни на диск, ни в состояние ящика.
    static func run(_ box: MailBox, password: MailSecret, connect: MailConnect, now: Date, timeouts: ImapTimeouts = ImapTimeouts(),
                    progress: @escaping @MainActor @Sendable (MailCheckProgress) -> Void) async -> Outcome {
        func tell(_ step: MailCheckStep, done: Bool = false, error: MailError? = nil) async {
            await progress(MailCheckProgress(step: step, done: done, error: error))
        }
        await tell(.server)
        var hosts: [String] = []
        let given = box.host.trimmingCharacters(in: .whitespaces)
        if !given.isEmpty {
            hosts = [given]
        } else if let known = MailAutoconfig.guess(address: box.address) {
            guard known.supported else {
                let e = MailError(.other, detail: "this mail service is not supported yet")
                await tell(.server, error: e)
                return Outcome(error: e)
            }
            hosts = [known.host]
        } else {
            hosts = MailAutoconfig.probeHosts(domain: MailAutoconfig.domain(of: box.address))
        }
        guard !hosts.isEmpty else {
            let e = MailError(.other, detail: "address has no server name")
            await tell(.server, error: e)
            return Outcome(error: e)
        }

        var target = box
        var session: ImapSession?
        var failure: MailError?
        for host in hosts {
            target.host = host
            do {
                let s = ImapSession(transport: try await connect(target), timeouts: timeouts)
                do {
                    try await s.connect()
                    session = s
                } catch {
                    await s.close()
                    throw error
                }
            } catch let e as MailError {
                failure = e
            } catch {
                failure = MailError(.other, detail: "connection failed")
            }
            // Нет согласия и нет прокси — ответ одинаков для любого имени: дальше не пробуем.
            if session != nil || failure?.reason == .directNotAllowed { break }
        }
        guard let s = session else {
            let e = failure ?? MailError(.serverUnreachable)
            if e.reason == .certificate {
                await tell(.server, done: true)
                await tell(.encryption)
                await tell(.encryption, error: e)
            } else {
                await tell(.server, error: e)
            }
            return Outcome(error: e)
        }
        await tell(.server, done: true)
        await tell(.encryption)
        await tell(.encryption, done: true)

        var step = MailCheckStep.login
        do {
            await tell(.login)
            try await s.login(user: target.loginName, password: loginSecret(password, box: target))
            await tell(.login, done: true)
            step = .folders
            await tell(.folders)
            let names = MailSync.pickFolders(try await s.listFolders())
            guard let inbox = names[.inbox] else { throw MailError(.other, detail: "no inbox folder") }
            await tell(.folders, done: true)
            step = .messages
            await tell(.messages)
            _ = try await s.examine(inbox)
            _ = try await s.uidSearch(since: MailSync.searchStart(now))
            await tell(.messages, done: true)
            await s.logout()
            return Outcome(error: nil, host: target.host)
        } catch {
            await s.close()
            let e = (error as? MailError) ?? MailError(.other, detail: "check failed")
            await tell(step, error: e)
            return Outcome(error: e)
        }
    }

    /// Пароль для команды входа. Пароль приложения Gmail показывают четвёрками через пробел — пробелы убираются.
    static func loginSecret(_ password: MailSecret, box: MailBox) -> MailSecret {
        guard MailAutoconfig.provider(of: box) == .gmail, password.reveal.contains(" ") else { return password }
        let compact = password.reveal.filter { $0 != " " }
        guard compact.count == 16, compact.unicodeScalars.allSatisfy({ $0.value >= 0x61 && $0.value <= 0x7A }) else { return password }
        return MailSecret(compact)
    }

    // MARK: Слова для человека

    /// Причина отказа одной строкой.
    static func title(for reason: MailError.Reason) -> String {
        switch reason {
        case .needsAppPassword: String(localized: "Нужен пароль приложения, а не обычный")
        case .imapDisabled: String(localized: "Доступ почтовых программ выключен")
        case .wrongPassword: String(localized: "Сервер не принял адрес или пароль")
        case .serverUnreachable: String(localized: "Сервер не отвечает на порту 993")
        case .proxyUnreachable: String(localized: "Прокси профиля не отвечает")
        case .directNotAllowed: String(localized: "Нет прокси и нет разрешения идти напрямую")
        case .certificate: String(localized: "Сертификат сервера не прошёл проверку")
        case .tooManyAttempts: String(localized: "Слишком много попыток — подождите")
        case .locked: String(localized: "Kaban заперт")
        case .parseFailed: String(localized: "Ответ сервера не удалось прочитать")
        case .other: String(localized: "Проверка не удалась")
        }
    }

    /// «Как исправить» — для причины и службы ящика.
    static func hint(for reason: MailError.Reason, provider: MailProvider) -> String {
        special(reason, provider) ?? general(reason)
    }

    static func hint(for error: MailError, box: MailBox?) -> String {
        hint(for: error.reason, provider: box.map(MailAutoconfig.provider) ?? .other)
    }

    /// Особые подсказки служб; `nil` — годится общая.
    private static func special(_ reason: MailError.Reason, _ provider: MailProvider) -> String? {
        switch (provider, reason) {
        case (.gmail, .needsAppPassword):
            String(localized: "Gmail не принимает обычный пароль. Включите двухэтапную проверку в аккаунте Google, откройте «Пароли приложений», создайте пароль и вставьте его сюда.")
        case (.gmail, .wrongPassword):
            String(localized: "Gmail принимает только пароль приложения из 16 букв. Создайте новый в аккаунте Google («Пароли приложений») и вставьте его — пробелы уберутся сами.")
        case (.gmail, .imapDisabled):
            String(localized: "Включите доступ почтовых программ в настройках Gmail: «Все настройки» → «Пересылка и POP/IMAP» → «Включить IMAP».")
        case (.gmail, .tooManyAttempts):
            String(localized: "Gmail ограничил число соединений. Подождите 15–30 минут и закройте другие почтовые программы, которые держат этот ящик.")
        case (.yandex, .wrongPassword):
            String(localized: "Яндекс отвечает так в двух случаях. Первый: выключен доступ почтовых программ — в настройках Яндекс Почты откройте «Почтовые программы» и включите «С сервера imap.yandex.ru по протоколу IMAP» и «Пароли приложений и OAuth-токены». Второй: введён обычный пароль — создайте пароль приложения в Яндекс ID («Безопасность» → «Пароли приложений») и вставьте его.")
        case (.yandex, .needsAppPassword):
            String(localized: "Яндекс не принимает обычный пароль. Создайте пароль приложения в Яндекс ID («Безопасность» → «Пароли приложений» → «Почта») и вставьте его сюда.")
        case (.yandex, .imapDisabled):
            String(localized: "Включите доступ почтовых программ в настройках Яндекс Почты: «Почтовые программы» → «С сервера imap.yandex.ru по протоколу IMAP».")
        case (.mailru, .needsAppPassword), (.mailru, .wrongPassword):
            String(localized: "Mail.ru требует пароль для внешних приложений: обычный пароль не подходит. Создайте его в настройках ящика: «Безопасность» → «Пароли для внешних приложений». Части ящиков Mail.ru даёт такой пароль только с платной подпиской.")
        case (.mailru, .imapDisabled):
            String(localized: "Mail.ru требует пароль для внешних приложений и включённый доступ почтовых программ. Для части ящиков это доступно только с платной подпиской.")
        case (.icloud, .needsAppPassword), (.icloud, .wrongPassword):
            String(localized: "iCloud принимает только пароль приложения. Создайте его на странице account.apple.com: «Вход и безопасность» → «Пароли приложений».")
        case (.yahoo, .needsAppPassword), (.yahoo, .wrongPassword):
            String(localized: "Yahoo принимает только пароль приложения. Создайте его в настройках аккаунта Yahoo: «Безопасность» → «Создать пароль приложения».")
        case (.outlook, _):
            String(localized: "Ящики Outlook, Hotmail и Live пока не поддерживаются — появятся позже.")
        default: nil
        }
    }

    private static func general(_ reason: MailError.Reason) -> String {
        switch reason {
        case .needsAppPassword:
            String(localized: "Создайте пароль приложения в настройках почтового сервиса и вставьте его вместо обычного пароля.")
        case .imapDisabled:
            String(localized: "Включите доступ почтовых программ (IMAP) в настройках ящика на странице сервиса и повторите проверку.")
        case .wrongPassword:
            String(localized: "Проверьте адрес и пароль. Если у сервиса включена двухэтапная проверка, нужен пароль приложения, а не обычный.")
        case .serverUnreachable:
            String(localized: "Проверьте адрес сервера и интернет. Kaban соединяется только по порту 993 с шифрованием. Попытка повторится сама.")
        case .proxyUnreachable:
            String(localized: "Проверьте прокси профиля в разделе «Прокси» или привяжите ящик к другому профилю. Напрямую этот ящик не пойдёт.")
        case .directNotAllowed:
            String(localized: "Привяжите ящик к профилю с прокси или включите «Разрешить напрямую, с моего адреса сети».")
        case .certificate:
            String(localized: "Сервер показал сертификат, которому Mac не доверяет. Проверьте адрес сервера. Если сертификаты подменяет антивирус или прокси, отключите подмену для почты.")
        case .tooManyAttempts:
            String(localized: "Сервис временно не пускает. Подождите 15–30 минут и нажмите «Проверить сейчас». Чаще не пробуйте: ящик могут заблокировать.")
        case .locked:
            String(localized: "Откройте Kaban — почта покажется после входа.")
        case .parseFailed:
            String(localized: "Сервер ответил не по правилам почты. Повторите позже и проверьте адрес сервера.")
        case .other:
            String(localized: "Повторите проверку. Если не помогает, проверьте адрес сервера и порт 993.")
        }
    }
}
