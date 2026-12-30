// Главные кнопки раздела в панели окна: со словами, пока места хватает, в узком окне — значками.
import SwiftUI

extension View {
    /// Раздел не уже `width` — слова помещаются.
    func toolbarWords(_ shown: Binding<Bool>, from width: CGFloat) -> some View {
        onGeometryChange(for: Bool.self) { $0.size.width >= width } action: { shown.wrappedValue = $0 }
    }
}
