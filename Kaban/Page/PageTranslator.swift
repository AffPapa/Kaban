// Перевод средствами macOS: какие языки есть, скачать язык, перевести куски текста. Зовёт `PageTranslation`.
import AppKit
import SwiftUI
import Translation

/// Есть ли перевод для пары языков на этом Mac.
enum TranslatorStatus: Sendable {
    case installed
    /// Переводить macOS умеет, но языковой пакет ещё не скачан.
    case needsDownload
    case unsupported
}

/// Кто переводит. В программе — только системный переводчик macOS (`SystemTranslator`); в тестах — свой, без системных окон.
@MainActor
protocol PageTranslator: AnyObject {
    func status(from: String, to: String) async -> TranslatorStatus
    /// Ответ — в том же порядке и того же числа, что вопрос.
    func translate(_ texts: [String], from: String, to: String, in window: NSWindow?) async throws -> [String]
    /// Показать системное окно загрузки языка. Вызывается только по нажатию человека.
    func download(from: String, to: String, in window: NSWindow?) async throws
}

/// Переводчик macOS: работает на самом Mac, страницы никуда не отправляет.
@available(macOS 15.0, *)
@MainActor
final class SystemTranslator: PageTranslator {
    func status(from: String, to: String) async -> TranslatorStatus { await Self.check(from, to) }

    private nonisolated static func check(_ from: String, _ to: String) async -> TranslatorStatus {
        switch await LanguageAvailability().status(from: .init(identifier: from), to: .init(identifier: to)) {
        case .installed: .installed
        case .supported: .needsDownload
        case .unsupported: .unsupported
        @unknown default: .unsupported
        }
    }

    func translate(_ texts: [String], from: String, to: String, in window: NSWindow?) async throws -> [String] {
        if #available(macOS 26.0, *) { return try await Self.direct(texts, from, to) }
        // До macOS 26 переводчик выдаётся только через вид SwiftUI: ставим в окно невидимый.
        return try await TranslationHost.run(from: from, to: to, in: window) { try await Self.batch(texts, $0) }
    }

    @available(macOS 26.0, *)
    private nonisolated static func direct(_ texts: [String], _ from: String, _ to: String) async throws -> [String] {
        try await batch(texts, TranslationSession(installedSource: .init(identifier: from), target: .init(identifier: to)))
    }

    private nonisolated static func batch(_ texts: [String], _ session: TranslationSession) async throws -> [String] {
        let asked = texts.enumerated().map { TranslationSession.Request(sourceText: $1, clientIdentifier: String($0)) }
        var out = texts
        for r in try await session.translations(from: asked) {
            if let i = r.clientIdentifier.flatMap(Int.init), out.indices.contains(i) { out[i] = r.targetText }
        }
        return out
    }

    func download(from: String, to: String, in window: NSWindow?) async throws {
        try await TranslationHost.run(from: from, to: to, in: window) { try await $0.prepareTranslation() }
    }
}

/// Невидимый вид, через который SwiftUI выдаёт сеанс перевода; живёт, пока идёт работа.
@available(macOS 15.0, *)
@MainActor
private enum TranslationHost {
    typealias Work<T> = @Sendable (TranslationSession) async throws -> T

    private struct Probe: View {
        let config: TranslationSession.Configuration
        let action: @Sendable (TranslationSession) async -> Void
        var body: some View {
            Color.clear.frame(width: 1, height: 1).translationTask(config) { @Sendable session in await action(session) }
        }
    }

    /// Ответ отдаётся один раз: окно могут закрыть раньше, чем SwiftUI выдаст сеанс.
    @MainActor
    private final class Once<T: Sendable> {
        var started = false
        private var continuation: CheckedContinuation<T, any Error>?
        init(_ c: CheckedContinuation<T, any Error>) { continuation = c }
        func finish(_ r: Result<T, any Error>) { continuation?.resume(with: r); continuation = nil }
    }

    static func run<T: Sendable>(from: String, to: String, in window: NSWindow?, _ work: @escaping Work<T>) async throws -> T {
        guard let content = window?.contentView else { throw PageTranslationError.noWindow }
        var host: NSView?
        defer { host?.removeFromSuperview() }
        return try await withCheckedThrowingContinuation { c in
            let once = Once(c)
            let config = TranslationSession.Configuration(source: .init(identifier: from), target: .init(identifier: to))
            let v = NSHostingView(rootView: Probe(config: config) { session in
                await MainActor.run { once.started = true }
                let r: Result<T, any Error>
                do { r = .success(try await work(session)) } catch { r = .failure(error) }
                await MainActor.run { once.finish(r) }
            })
            v.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
            content.addSubview(v)
            host = v
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                MainActor.assumeIsolated { if !once.started { once.finish(.failure(PageTranslationError.noWindow)) } }
            }
        }
    }
}

enum PageTranslationError: Error { case noWindow }
