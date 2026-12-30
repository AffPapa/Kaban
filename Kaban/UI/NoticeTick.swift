import Combine
import Foundation

/// Перерисовка по уведомлениям и работа «при показе» для строк интерфейса, которые бывают пустыми.
///
/// Зачем: `.onAppear` и `.task` на пустой группе (`Group { if … }` без содержимого) не срабатывают, а в форме пустая
/// строка не создаётся вовсе. Строка, которая читала своё состояние в `.onAppear`, не появлялась никогда (найдено
/// живьём 24.12.2026: выключатель экономии трафика в карточке профиля и «N куки с M сайтов»).
/// Правило: «показываться ли» решается прямо при отрисовке, подписка и разовая работа живут в этом объекте.
@MainActor
final class NoticeTick: ObservableObject {
    /// Растёт с каждым уведомлением; `body` читает его, чтобы перерисоваться.
    @Published private(set) var value = 0
    private var bag: Set<AnyCancellable> = []
    private var lastKey: AnyHashable?

    init(_ names: Notification.Name...) {
        for name in names {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] _ in
                    if Thread.isMainThread {
                        MainActor.assumeIsolated { self?.value += 1 }
                    } else {
                        Task { @MainActor in self?.value += 1 }
                    }
                }
                .store(in: &bag)
        }
    }

    /// Работа при первом показе и при смене ключа (как `.task(id:)`, но срабатывает и у пустой строки).
    /// Зовётся из `body`; сама ничего не публикует.
    func onShow(_ key: AnyHashable, _ work: @escaping @MainActor () async -> Void) {
        guard lastKey != key else { return }
        lastKey = key
        Task { @MainActor in await work() }
    }
}
