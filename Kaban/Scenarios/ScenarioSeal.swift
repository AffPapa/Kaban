// Отпечаток скрытой части подписи в записи шага сценария: закрыт секретом установки, перебором не открывается.
import CryptoKit
import Foundation

/// Числа от четырёх цифр и хвост длинной подписи в запись шага не попадают («Оплатить • ₽»), но при повторе сверяются:
/// «Оплатить 1 500 ₽» и «Оплатить 25 000 ₽» — разные кнопки. Для этого в записи лежит отпечаток скрытого, закрытый так:
/// - скрипт страницы (мир программы) отдаёт два 32-битных отпечатка — подписи целиком и подписи без счётчика в скобках;
///   сами числа из скрипта не выходят;
/// - программа складывает каждый отпечаток (исключающим «или») с одноразовой накладкой — куском HMAC-SHA256 от случайной
///   соли шага с ключом установки; в запись идут соль и два закрытых числа. Открытый отпечаток не хранится нигде;
/// - ключ установки (32 случайных байта) лежит в Связке ключей и в базу не пишется. В копию базы он попадает только
///   вместе с остальными секретами, под паролем копии.
/// Без ключа закрытое число — равновероятно любое: накладка одноразовая (соль у каждого шага своя), поэтому перебором
/// сумму, телефон или номер карты по записи, базе или её копии не восстановить. С другим ключом (другой Mac, копия без
/// секретов) отпечаток не сойдётся — такой шаг ничего не нажмёт и попросит записать его заново.
enum ScenarioSeal {
    static let keyName = "scenario.seal-key"

    /// Ключ установки; `create` — завести, если его ещё нет (при записи шага). При повторе без ключа сверять нечем.
    static func key(in store: SecretStore, create: Bool) -> SymmetricKey? {
        if let text = store.get(keyName), let data = Data(base64Encoded: text), data.count == 32 { return SymmetricKey(data: data) }
        // Новый ключ — только когда прежнего точно нет. Связка ключей не ответила или запись испорчена — прежний ключ
        // не затираем: с новым ключом все записанные раньше шаги со скрытым числом перестали бы сверяться.
        guard create, case .missing = store.lookup(keyName) else { return nil }
        let key = SymmetricKey(size: .bits256)
        let text = key.withUnsafeBytes { Data($0).base64EncodedString() }
        guard store.set(keyName, text), store.get(keyName) == text else { return nil }
        return key
    }

    /// Две одноразовые накладки шага.
    private static func pads(_ salt: String, _ key: SymmetricKey) -> (UInt32, UInt32) {
        let mac = Array(HMAC<SHA256>.authenticationCode(for: Data(("scenario-seal-1|" + salt).utf8), using: key))
        func word(_ at: Int) -> UInt32 { mac[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) } }
        return (word(0), word(4))
    }

    /// Закрыть пару отпечатков из сообщения скрипта (`["1x2y3z", "…"]`, 32 бита в записи по основанию 36).
    /// nil — отпечатков нет, они испорчены или Связка ключей не дала ключ: шаг останется без сверки и не нажмёт ничего.
    static func seal(_ raw: Any?, in store: SecretStore) -> String? {
        guard let pair = raw as? [String], pair.count == 2, let a = UInt32(pair[0], radix: 36), let b = UInt32(pair[1], radix: 36),
              let key = key(in: store, create: true) else { return nil }
        let salt = String(UInt64.random(in: .min ... .max), radix: 36)
        let pad = pads(salt, key)
        return [salt, String(a ^ pad.0, radix: 36), String(b ^ pad.1, radix: 36)].joined(separator: ".")
    }

    /// Открыть для скрипта страницы — только в память, на время шага.
    static func open(_ sealed: String?, in store: SecretStore) -> [String: String]? {
        guard let parts = sealed?.split(separator: ".").map(String.init), parts.count == 3, !parts[0].isEmpty,
              let a = UInt32(parts[1], radix: 36), let b = UInt32(parts[2], radix: 36), let key = key(in: store, create: false) else { return nil }
        let pad = pads(parts[0], key)
        return ["num": String(a ^ pad.0, radix: 36), "out": String(b ^ pad.1, radix: 36)]
    }
}
