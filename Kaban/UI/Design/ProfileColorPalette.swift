import AppKit

/// Цвет профиля → системный цвет (плашка профиля, пульт, карточки, группы вкладок).
enum ProfileColorPalette {
    static func color(_ c: ProfileColor) -> NSColor {
        switch c {
        case .blue: .systemBlue; case .green: .systemGreen; case .orange: .systemOrange; case .red: .systemRed
        case .purple: .systemPurple; case .pink: .systemPink; case .teal: .systemTeal; case .gray: .systemGray
        case .yellow: .systemYellow; case .brown: .systemBrown
        }
    }
}
