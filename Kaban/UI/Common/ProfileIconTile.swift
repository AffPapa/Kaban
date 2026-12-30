// Значок профиля на подложке его цвета — как в таблице профилей. Точка в интерфейсе означает только состояние.
import SwiftUI

struct ProfileIconTile: View {
    let icon: String
    let color: ProfileColor
    var side: CGFloat = 20

    var body: some View {
        RoundedRectangle(cornerRadius: side / 4, style: .continuous).fill(Color(nsColor: ProfileColorPalette.color(color)).opacity(0.22))
            .frame(width: side, height: side)
            .overlay { Text(verbatim: icon).font(.system(size: side * 0.6)) }
            .accessibilityHidden(true)
    }
}
