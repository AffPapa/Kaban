// Где маскировка неполная (строгие сайты) и что делать с фоновыми службами сайтов.
import Foundation
import WebKit

/// Фоновые службы сайтов (Service Worker). Подменить значения внутри службы WebKit не даёт, а в ней видны настоящие
/// часовой пояс, язык и число ядер и жив WebTransport. Поэтому в профиле с прокси или с маскировкой службы выключены:
/// скрипт защиты отвечает отказом на регистрацию (`ShieldOptions.serviceWorkersOff`), а уже поставленные удаляются.
/// В профиле без прокси и без маскировки («Личный») службы работают как обычно.
@MainActor
enum ServiceWorkerPolicy {
    /// Выключены ли службы: есть прокси или включена маскировка.
    static func isOff(hasProxy: Bool, maskingOn: Bool) -> Bool { hasProxy || maskingOn }

    /// Удалить уже поставленные службы из хранилища профиля. Вызывается при создании каждой вкладки профиля,
    /// где службы выключены: так убираются и старые службы, и те, что поставил воркер сайта со строгой CSP
    /// (там скрипта защиты нет, и отказать в регистрации нечем).
    static func purge(_ store: WKWebsiteDataStore, completion: (@MainActor @Sendable () -> Void)? = nil) {
        store.removeData(ofTypes: [WKWebsiteDataTypeServiceWorkerRegistrations], modifiedSince: .distantPast) {
            Task { @MainActor in completion?() }
        }
    }
}

/// Где маскировка на сайте неполная: правила безопасности самого сайта (CSP из заголовка ответа) не пускают обёртку
/// фоновых скриптов, и они видят настоящие часовой пояс, язык и число ядер. Только показ: закрыть это нечем.
/// CSP из тега `<meta>` по заголовкам не видна — ответ может быть неполным.
enum MaskingLimits {
    /// Заголовки ответа главной страницы → маскировка в фоновых скриптах не действует.
    static func isPartial(responseHeaders: [AnyHashable: Any]) -> Bool {
        for (k, v) in responseHeaders {
            guard let name = k as? String, name.caseInsensitiveCompare("Content-Security-Policy") == .orderedSame,
                  let value = v as? String else { continue }
            if isPartial(csp: value) { return true }
        }
        return false
    }

    /// Одно значение заголовка (политики через запятую): Trusted Types или правило для воркеров без `blob:`.
    static func isPartial(csp: String) -> Bool {
        for policy in csp.split(separator: ",") {
            var directives: [String: [String]] = [:]
            for part in policy.split(separator: ";") {
                let tokens = part.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
                guard let name = tokens.first, directives[name] == nil else { continue }
                directives[name] = Array(tokens.dropFirst())
            }
            if directives["require-trusted-types-for"] != nil { return true }
            let workers = directives["worker-src"] ?? directives["child-src"] ?? directives["script-src"] ?? directives["default-src"]
            if let workers, !workers.contains("blob:") { return true }
        }
        return false
    }
}
