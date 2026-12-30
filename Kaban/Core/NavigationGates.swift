// Предохранители вкладки: секретные адреса, открытие других программ, поток загрузок, падения по кругу.
import Foundation
import WebKit

/// Адреса с одноразовыми секретами входа и страницы оплаты: синхронизатор их не повторяет в других профилях.
/// Только явные признаки — обычные параметры вроде `?state=CA`, `?code=PROMO`, `?key=…` синхронизацию не останавливают.
/// Список — только здесь.
enum SensitiveURL {
    enum Reason: Equatable { case login, payment }

    /// Имена параметров (в запросе и после #), которые сами по себе означают секрет входа.
    static let parameterNames: Set<String> = [
        "token", "access_token", "id_token", "refresh_token", "auth_token", "authtoken", "login_token", "magic_token",
        "reset_token", "confirmation_token", "invite_token", "verification_token", "otp", "otp_code", "magic_link", "magiclink",
        "jwt", "password", "passwd", "pwd", "client_secret", "sessionid", "session_id", "session_token", "x-amz-signature",
        "x-amz-security-token", "saml_response", "samlresponse",
    ]
    /// Имена на «…_token/-token», которые секретом не являются (страницы списка, курсор).
    static let harmlessTokenNames: Set<String> = ["page_token", "pagetoken", "next_token", "nexttoken", "continuation_token", "sync_token", "cursor_token"]
    /// Слова в пути (целыми словами), означающие вход: /magic-link/…, /oauth/…, /reset-password/…
    static let loginPathWords: Set<String> = ["magic", "otp", "oauth", "oauth2", "sso", "saml", "passwordless", "onetime", "password", "token"]
    /// Слова в пути, означающие оплату: /checkout, /pay/…, /payment, /billing, 3-D Secure.
    static let paymentPathWords: Set<String> = ["checkout", "pay", "payment", "payments", "billing", "3ds", "3dsecure", "acs"]

    static func reason(_ url: URL) -> Reason? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var names = Set((c.queryItems ?? []).map { $0.name.lowercased() })
        var words = c.path.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        // После # бывает свой адрес страницы: «#/login?token=…», «#?code=…&state=…», «#/checkout». Маршрут (начинается
        // с «/» или «!») проверяем как путь, параметры после «?» — как параметры. Якорь «#password» в справке — не маршрут.
        if let f = c.fragment?.lowercased() {
            let parts = f.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            let route = parts.count > 1 || f.hasPrefix("/") || f.hasPrefix("!") ? String(parts[0]) : ""
            let params = parts.count > 1 ? String(parts[1]) : route.isEmpty ? f : ""
            if params.contains("=") {
                names.formUnion(params.split(separator: "&").compactMap { $0.split(separator: "=", maxSplits: 1).first.map(String.init) })
            }
            if route.hasPrefix("/") || route.hasPrefix("!") {
                words += route.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            }
        }
        if names.contains(where: isSecretName) { return .login }
        // code= — секрет только вместе с признаком входа: state= (ответ OAuth) или /callback, /oauth в пути.
        if names.contains("code"), names.contains("state") || words.contains(where: { ["callback", "oauth", "oauth2", "auth", "sso"].contains($0) }) {
            return .login
        }
        if words.contains(where: loginPathWords.contains) { return .login }
        if words.contains(where: paymentPathWords.contains) { return .payment }
        return nil
    }

    static func isOneTime(_ url: URL) -> Bool { reason(url) != nil }

    private static func isSecretName(_ n: String) -> Bool {
        if parameterNames.contains(n) { return true }
        guard n.hasSuffix("_token") || n.hasSuffix("-token") else { return false }
        return !harmlessTokenNames.contains(n.replacingOccurrences(of: "-", with: "_"))
    }
}

/// «Открыть в другом приложении?»: не больше одного вопроса на одно действие пользователя и одного — на страницу без нажатия.
enum ExternalOpenGate {
    enum Decision: Equatable { case ignore, askForGesture, askWithoutGesture }
    /// Нажатие считается, если было не раньше этого срока назад.
    static let gestureWindow: TimeInterval = 1.0

    static func decide(now: Date, lastUserInput: Date?, lastPromptAt: Date?, promptOpen: Bool, askedWithoutGesture: Bool) -> Decision {
        if promptOpen { return .ignore }
        if let input = lastUserInput, now.timeIntervalSince(input) <= gestureWindow, lastPromptAt.map({ $0 < input }) ?? true {
            return .askForGesture
        }
        return askedWithoutGesture ? .ignore : .askWithoutGesture
    }
}

/// Загрузка файлов: по нажатию — сразу, без нажатия — с вопросом (разрешение на сайт до закрытия вкладки).
enum DownloadGate {
    /// Сколько секунд после нажатия пользователя переход ещё считается «его» (сервер может ответить файлом не сразу).
    static let navigationGestureWindow: TimeInterval = 10

    static func allowsSilently(hadGesture: Bool, hostAllowed: Bool) -> Bool { hadGesture || hostAllowed }
}

/// Падения процесса страницы: первое — тихая перезагрузка, второе подряд (в течение минуты) — страница «упала», без круга.
enum CrashLoopGuard {
    static let window: TimeInterval = 60

    static func next(count: Int, lastCrash: Date?, now: Date) -> Int {
        guard let last = lastCrash, now.timeIntervalSince(last) <= window else { return 1 }
        return count + 1
    }

    static func shouldShowError(_ count: Int) -> Bool { count >= 2 }
}

/// Кто может открыть страницу kaban://: само приложение (адресная строка, меню, вкладка), история «назад/вперёд»
/// и сами встроенные страницы. Сайт — нет, и во фрейм kaban:// не встраивается.
enum InternalNavigationPolicy {
    static func allows(isMainFrame: Bool, appInitiated: Bool, navigationType: WKNavigationType, currentURL: URL?) -> Bool {
        guard isMainFrame else { return false }
        if appInitiated || navigationType == .backForward { return true }
        guard let cur = currentURL, cur.scheme?.lowercased() == "kaban" else { return false }
        return cur.host?.lowercased() != ErrorPage.host   // со страницы ошибки — только её собственные кнопки
    }
}
