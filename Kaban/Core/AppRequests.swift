import Foundation

/// Общие правила для собственных запросов приложения (значки, подсказки поиска): как Safari, без куки и кэша, через прокси профиля.
enum AppRequests {
    static func configuration(proxy: ProxyEndpoint?, language: String?, timeout: TimeInterval) -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.httpCookieStorage = nil          // никаких общих куки между профилями
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.urlCache = nil
        var headers = ["User-Agent": SafariIdentity.userAgent]
        if let al = SafariIdentity.acceptLanguage(language) { headers["Accept-Language"] = al }
        cfg.httpAdditionalHeaders = headers
        if let proxy { cfg.proxyConfigurations = [proxy.makeConfiguration()] }
        return cfg
    }
}
