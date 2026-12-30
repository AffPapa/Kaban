// Ошибка системы → слова для человека: что случилось и что сделать. В журнал уходят только коды системы.
// Зовут загрузки (`DownloadManager`); годится любой плашке, которая показывала `localizedDescription`.
import Foundation

enum ErrorWords {
    /// Что случилось — без привязки к месту: по нему место подбирает свои слова («нажмите „Повторить“»).
    enum Kind: Equatable {
        case noSpace, noAccess, missing, readOnly, fileFailed
        case offline, timeout, dropped, unreachable, noHost, insecure, badAnswer
        case cancelled, unknown
    }

    /// Причина по коду ошибки; у обёртки («не удалось записать файл») смотрим и вложенную ошибку — в ней бывает «нет места».
    static func kind(_ error: any Error) -> Kind {
        if error is CancellationError { return .cancelled }
        var e: NSError? = error as NSError
        var general = Kind.unknown
        for _ in 0..<4 {
            guard let now = e else { break }
            let k = own(now)
            if k != .unknown, k != .fileFailed { return k }
            if k == .fileFailed { general = k }
            e = now.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return general
    }

    private static func own(_ e: NSError) -> Kind {
        switch (e.domain, e.code) {
        case (NSURLErrorDomain, NSURLErrorCancelled), (NSCocoaErrorDomain, NSUserCancelledError): .cancelled
        case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet), (NSURLErrorDomain, NSURLErrorDataNotAllowed),
             (NSURLErrorDomain, NSURLErrorInternationalRoamingOff), (NSPOSIXErrorDomain, 50), (NSPOSIXErrorDomain, 51): .offline
        case (NSURLErrorDomain, NSURLErrorTimedOut), (NSPOSIXErrorDomain, 60): .timeout
        case (NSURLErrorDomain, NSURLErrorNetworkConnectionLost), (NSPOSIXErrorDomain, 32), (NSPOSIXErrorDomain, 53), (NSPOSIXErrorDomain, 54): .dropped
        case (NSURLErrorDomain, NSURLErrorCannotConnectToHost), (NSPOSIXErrorDomain, 61), (NSPOSIXErrorDomain, 65): .unreachable
        case (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorDNSLookupFailed): .noHost
        case (NSURLErrorDomain, NSURLErrorClientCertificateRequired ... NSURLErrorSecureConnectionFailed): .insecure
        case (NSURLErrorDomain, NSURLErrorBadServerResponse), (NSURLErrorDomain, NSURLErrorResourceUnavailable),
             (NSURLErrorDomain, NSURLErrorCannotParseResponse), (NSURLErrorDomain, NSURLErrorCannotDecodeContentData),
             (NSURLErrorDomain, NSURLErrorCannotDecodeRawData), (NSURLErrorDomain, NSURLErrorHTTPTooManyRedirects): .badAnswer
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, 28), (NSPOSIXErrorDomain, 69): .noSpace
        case (NSCocoaErrorDomain, NSFileWriteNoPermissionError), (NSCocoaErrorDomain, NSFileReadNoPermissionError),
             (NSURLErrorDomain, NSURLErrorNoPermissionsToReadFile), (NSPOSIXErrorDomain, 1), (NSPOSIXErrorDomain, 13): .noAccess
        case (NSCocoaErrorDomain, NSFileNoSuchFileError), (NSCocoaErrorDomain, NSFileReadNoSuchFileError),
             (NSURLErrorDomain, NSURLErrorFileDoesNotExist), (NSPOSIXErrorDomain, 2): .missing
        case (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError), (NSPOSIXErrorDomain, 30): .readOnly
        case (NSURLErrorDomain, NSURLErrorCannotMoveFile ... NSURLErrorCannotCreateFile), (NSCocoaErrorDomain, NSFileWriteUnknownError),
             (NSCocoaErrorDomain, NSFileWriteFileExistsError): .fileFailed
        default: .unknown
        }
    }

    /// Слова для причины. Место со своей кнопкой («Повторить») заменяет их своими.
    static func text(_ kind: Kind) -> String {
        switch kind {
        case .noSpace: String(localized: "Нет места на диске. Освободите место и попробуйте ещё раз.")
        case .noAccess: String(localized: "Нет доступа к файлу или папке. Выберите другое место.")
        case .missing: String(localized: "Файл или папка не найдены. Проверьте, на месте ли они.")
        case .readOnly: String(localized: "Этот диск только для чтения. Выберите другое место.")
        case .fileFailed: String(localized: "Не удалось записать файл. Попробуйте ещё раз.")
        case .offline: String(localized: "Нет подключения к интернету.")
        case .timeout: String(localized: "Сайт не ответил вовремя. Попробуйте ещё раз.")
        case .dropped: String(localized: "Соединение оборвалось. Попробуйте ещё раз.")
        case .unreachable: String(localized: "Не удалось подключиться к сайту. Проверьте сеть и прокси.")
        case .noHost: String(localized: "Адрес сайта не найден. Проверьте, нет ли опечатки.")
        case .insecure: String(localized: "Не удалось установить защищённое соединение с сайтом.")
        case .badAnswer: String(localized: "Сайт ответил ошибкой. Попробуйте позже.")
        case .cancelled: String(localized: "Отменено")
        case .unknown: String(localized: "Не получилось. Попробуйте ещё раз.")
        }
    }

    static func text(_ error: any Error) -> String { text(kind(error)) }

    /// Слова для человека; в журнал — где случилось и коды системы (с вложенной ошибкой). Имён файлов и адресов в журнале нет.
    static func say(_ error: any Error, at place: String, _ words: (Kind) -> String = { ErrorWords.text($0) }) -> String {
        NSLog("Kaban: %@ — %@", place, raw(error))
        return words(kind(error))
    }

    /// «NSURLErrorDomain -1005 ← NSPOSIXErrorDomain 54».
    static func raw(_ error: any Error) -> String {
        var parts: [String] = [], e: NSError? = error as NSError
        while let now = e, parts.count < 4 {
            parts.append("\(now.domain) \(now.code)")
            e = now.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return parts.joined(separator: " ← ")
    }
}
