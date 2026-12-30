import AppKit

/// По чему окно профиля отличают от остальных: цвет, значок, имя и номер профиля. Из этого собираются плашка профиля
/// в адресной строке, тонкая полоска под панелью окна и строка окна в меню «Окно».
/// У «Личного» (основной профиль, обычный браузер) и у частного окна цвета и номера нет — они выглядят как обычные:
/// цвет там означал бы «рабочий аккаунт», которого нет.
struct WindowIdentity: Equatable {
    var name: String
    var icon: String
    /// Постоянный номер профиля («#37», тот же, что в таблице профилей и в ⌘K).
    var number: Int?
    /// Цвет рабочего профиля; nil — «Личный», частное окно или профиль уже удалён.
    var color: ProfileColor?
    var isPrivate = false

    @MainActor
    static func of(_ ref: ProfileRef) -> WindowIdentity {
        let app = BrowserApp.shared
        switch ref {
        case .privateSession:
            return WindowIdentity(name: String(localized: "Частное окно"), icon: "🕶", isPrivate: true)
        case .workChat: return WindowIdentity(name: app.profileName(ref), icon: "💬")
        case .persistent(let id):
            guard let p = app.profiles.profile(id) else { return WindowIdentity(name: app.profileName(ref), icon: "🐗") }
            let personal = id == app.database.personalProfileID
            // Пока профилей мало, номера на плашке и в меню «Окно» нет: к имени он ничего не добавляет (`PultScale`).
            // Имя скрыто — номер нужен всегда: больше окна отличать не по чему, кроме цвета.
            let hidden = ProfileNameMask.isOn
            let numbered = !personal && (hidden || PultScale.showsNumber(PultScale.count))
            return WindowIdentity(name: hidden ? String(localized: "Профиль") : p.name, icon: hidden ? "" : p.icon, number: numbered ? ProfileListCache.shared.number(id) : nil,
                                  color: personal ? nil : p.color)
        }
    }

    /// «#37» или пусто, если номера нет.
    var numberText: String { number.map { "#\($0)" } ?? "" }

    /// Строка окна в меню «Окно»: сначала профиль (по нему и ищут окно), потом страница — «🦊 Магазин А · #37 — Instagram».
    /// У «Личного» и частного окна — «Страница — Профиль».
    func menuTitle(page: String?) -> String {
        let p = (page?.isEmpty == false) ? page! : "Kaban"
        guard color != nil else { return "\(p) — \(name)" }
        return (icon.isEmpty ? name : "\(icon) \(name)") + (number == nil ? "" : " · \(numberText)") + " — \(p)"
    }
}

/// Цвета плашки профиля: заливка — цвет профиля, текст — белый, а на светлых цветах тёмный.
enum ProfileChipColors {
    /// Яркость цвета по правилам доступности (0 — чёрный, 1 — белый).
    static func luminance(_ color: NSColor) -> CGFloat {
        guard let c = color.usingColorSpace(.sRGB) else { return 0.5 }
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
    }

    /// Во сколько раз одна яркость отличается от другой (от 1 до 21; для текста нужно не меньше 4,5).
    static func contrast(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    /// Тёмный текст плашки (на жёлтом, бирюзовом и других светлых цветах белый не читается).
    static let darkText = NSColor(white: 0.08, alpha: 1)

    /// Наименьший контраст белого текста с заливкой: как у системных значков (белое на красном, синем, фиолетовом).
    static let whiteTextMinContrast: CGFloat = 3

    /// Белый текст, пока он читается на этой заливке; на светлых цветах (жёлтый, зелёный, оранжевый, бирюзовый) — тёмный.
    /// Считать внутри текущей темы окна: системные цвета в светлой и тёмной теме разные.
    static func text(on fill: NSColor) -> NSColor {
        contrast(luminance(fill), 1) >= whiteTextMinContrast ? .white : darkText
    }

    @MainActor
    static func isDot(_ image: NSImage) -> Bool { dots.values.contains { $0 === image } }

    /// Изображение-кружок цвета профиля для меню «Окно» (одно на цвет).
    @MainActor private static var dots: [ProfileColor: NSImage] = [:]

    @MainActor
    static func dot(_ color: ProfileColor) -> NSImage {
        if let d = dots[color] { return d }
        let side = AddressBarStyle.menuDotSize
        let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            ProfileColorPalette.color(color).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        img.accessibilityDescription = color.title
        dots[color] = img
        return img
    }
}
