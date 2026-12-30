// Почта: настоящий «поток байтов» до почтового сервера на `NWConnection`. Шифрование TLS с первого байта, только порт 993
// (иной порт — отказ ещё до соединения), сертификат проверяет система, есть пределы времени на соединение и на чтение.
// Через прокси или напрямую — решает не этот файл, а `MailProxy.route`: сюда приходит уже готовое решение.
import Foundation
import Network
import Security

#if DEBUG
/// Стенд проверок (`scripts/test_imap.py`): только в отладочной сборке и только для этого Mac разрешены другой порт
/// и самодельный сертификат. В сборке для людей этого кода нет — за этим следит `scripts/check_bundle.sh`.
enum MailTestStand {
    /// Имя, которого нет ни в одном DNS: до сервера стенда по нему можно дойти только через подменный прокси стенда.
    static let proxiedName = "kaban-test-imap.invalid"

    /// Порт стенда из окружения прогона; вне прогона — `nil`, и поблажек нет вовсе.
    static var port: Int? { ProcessInfo.processInfo.environment["KABAN_TESTIMAP_PORT"].flatMap(Int.init) }

    /// Это сервер стенда: адрес этого Mac (или имя стенда) и ровно порт стенда.
    static func allows(host: String, port: Int) -> Bool {
        (host == "127.0.0.1" || host == proxiedName) && Self.port == port
    }
}
#endif

/// Соединение с почтовым сервером. Создаёт его `MailProxy`; само решений о пути не принимает.
final class MailNetTransport: MailTransport, @unchecked Sendable {
    let host: String
    let port: Int
    /// Прокси профиля; `nil` — напрямую (сюда такое приходит только при согласии человека, см. `MailProxy.route`).
    private let proxy: ProxyEndpoint?
    private let connectTimeout: TimeInterval
    private let readTimeout: TimeInterval

    private let queue = DispatchQueue(label: "kaban.mail.net")
    private let lock = NSLock()
    private var connection: NWConnection?
    private var closed = false
    /// Часы предела чтения: одни на соединение, заводятся на каждое чтение и останавливаются, когда байты пришли.
    private var readTimer: (any DispatchSourceTimer)?
    private var timedOut = false

    /// - Parameters:
    ///   - connectTimeout: сколько ждать соединения и рукопожатия шифрования.
    ///   - readTimeout: сколько ждать байт от сервера; больше самого долгого ожидания писем (29 минут по правилам IMAP).
    init(host: String, port: Int, proxy: ProxyEndpoint?, connectTimeout: TimeInterval = 30, readTimeout: TimeInterval = 35 * 60) {
        self.host = host
        self.port = port
        self.proxy = proxy
        self.connectTimeout = connectTimeout
        self.readTimeout = readTimeout
    }

    var viaProxy: Bool { proxy != nil }

    /// Порт разрешён: 993 и больше никакой (в отладочной сборке ещё порт стенда на этом Mac).
    static func allowsPort(host: String, port: Int) -> Bool {
        if port == MailRules.port { return true }
        #if DEBUG
        return MailTestStand.allows(host: host, port: port)
        #else
        return false
        #endif
    }

    /// Настройки соединения: TLS не ниже 1.2 с первого байта; с прокси — только через него, запасного прямого пути нет.
    func makeParameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        #if DEBUG
        if MailTestStand.allows(host: host, port: port) {   // самодельный сертификат стенда
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) }, queue)
        }
        #endif
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(connectTimeout.rounded(.up))
        let parameters = NWParameters(tls: tls, tcp: tcp)
        if let proxy {
            var endpoint = proxy
            endpoint.excludedDomains = []   // исключения «напрямую» — для сайтов; почтовый сервер мимо прокси не идёт
            let context = NWParameters.PrivacyContext(description: "kaban.mail")
            context.proxyConfigurations = [endpoint.makeConfiguration()]   // allowFailover = false: прокси упал — связи нет
            parameters.setPrivacyContext(context)
        }
        return parameters
    }

    func open() async throws {
        guard Self.allowsPort(host: host, port: port), let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else {
            throw MailError(.other, detail: "only port \(MailRules.port) is allowed")
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: makeParameters())
        let alreadyClosed: Bool = lock.withLock {
            if closed || self.connection != nil { return true }
            self.connection = connection
            return false
        }
        guard !alreadyClosed else { throw MailError(.serverUnreachable, detail: "closed") }
        let viaProxy = viaProxy
        let once = Once()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if once.first() { done.resume() }
                    case .failed(let error), .waiting(let error):
                        // «Ждём сети» для почты — отказ: повторит очередь, а не соединение само.
                        if once.first() { connection.cancel(); done.resume(throwing: Self.map(error, viaProxy: viaProxy, connecting: true)) }
                    case .cancelled:
                        if once.first() { done.resume(throwing: MailError(viaProxy ? .proxyUnreachable : .serverUnreachable, detail: "connection cancelled")) }
                    default: break
                    }
                }
                queue.asyncAfter(deadline: .now() + connectTimeout) {
                    if once.first() {
                        connection.cancel()
                        done.resume(throwing: MailError(viaProxy ? .proxyUnreachable : .serverUnreachable, detail: "no connection in time"))
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }

    func read(upTo max: Int) async throws -> Data {
        let connection: NWConnection? = lock.withLock {
            guard !closed, let connection = self.connection else { return nil }
            if readTimer == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.setEventHandler { [weak self] in self?.readTimedOut() }
                timer.resume()
                readTimer = timer
            }
            readTimer?.schedule(deadline: .now() + readTimeout)
            return connection
        }
        guard let connection else { throw MailError(.serverUnreachable, detail: "closed") }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, any Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: Swift.max(1, max)) { [weak self] data, _, _, error in
                    let late = self?.lock.withLock { () -> Bool in
                        self?.readTimer?.schedule(deadline: .distantFuture)   // чтение кончилось: предел времени больше не действует
                        return self?.timedOut ?? false
                    } ?? false
                    if let data, !data.isEmpty { done.resume(returning: data) }
                    else if late { done.resume(throwing: MailError(.serverUnreachable, detail: "server is silent for too long")) }
                    else if let error { done.resume(throwing: Self.map(error, viaProxy: false, connecting: false)) }
                    else { done.resume(returning: Data()) }   // сервер закрыл соединение без ошибки
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }

    func write(_ data: Data) async throws {
        let connection = lock.withLock { closed ? nil : self.connection }
        guard let connection else { throw MailError(.serverUnreachable, detail: "closed") }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error { done.resume(throwing: Self.map(error, viaProxy: false, connecting: false)) } else { done.resume() }
                })
            }
        } onCancel: {
            connection.cancel()
        }
    }

    func close() async {
        let connection = lock.withLock { () -> NWConnection? in
            closed = true
            readTimer?.cancel()
            readTimer = nil
            defer { self.connection = nil }
            return self.connection
        }
        connection?.cancel()
    }

    /// Сервер молчит дольше предела: соединение рвётся, ждущее чтение получает ошибку.
    private func readTimedOut() {
        let connection = lock.withLock { () -> NWConnection? in
            guard !closed else { return nil }
            timedOut = true
            return self.connection
        }
        connection?.cancel()
    }

    /// Ошибка сети → ошибка почты. До готовности соединения через прокси любой сбой, кроме сертификата, считается сбоем
    /// прокси: отличить «прокси не дошёл до сервера» от «прокси не отвечает» система не даёт. Адресов в пояснении нет.
    static func map(_ error: NWError, viaProxy: Bool, connecting: Bool) -> MailError {
        switch error {
        case .tls(let status):
            let certificate: Set<OSStatus> = [errSSLXCertChainInvalid, errSSLBadCert, errSSLUnknownRootCert, errSSLNoRootCert, errSSLCertExpired,
                                              errSSLCertNotYetValid, errSSLHostNameMismatch, errSSLPeerBadCert, errSSLPeerUnsupportedCert,
                                              errSSLPeerCertRevoked, errSSLPeerCertExpired, errSSLPeerCertUnknown, errSSLPeerUnknownCA]
            return MailError(certificate.contains(status) ? .certificate : .serverUnreachable, detail: "TLS \(status)")
        case .posix(let code):
            return MailError(viaProxy && connecting ? .proxyUnreachable : .serverUnreachable, detail: String(cString: strerror(code.rawValue)))
        case .dns:
            return MailError(viaProxy && connecting ? .proxyUnreachable : .serverUnreachable, detail: "server name is not found")
        default:
            return MailError(viaProxy && connecting ? .proxyUnreachable : .serverUnreachable, detail: "network error")
        }
    }

    /// «Только один раз»: состояние соединения приходит несколько раз, а продолжение будят единожды.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool { lock.withLock { if used { return false }; used = true; return true } }
    }
}
