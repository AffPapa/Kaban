import SwiftUI

/// Текст поля поиска раздела «Профили» и задержка перед уходом запроса в модель.
///
/// Текст лежит здесь, а не в `@State` раздела, и раздел за этим объектом не следит: иначе каждая буква перерисовывала
/// бы раздел со всеми строками, а потом ещё раз — когда запрос дошёл до модели.
@MainActor
final class ProfileSearchRelay {
    /// Сколько поле ждёт после буквы, прежде чем запрос уйдёт в модель (набор слова — один пересчёт, а не на каждую букву).
    static let delay: Duration = .milliseconds(120)

    /// Что сейчас написано в поле.
    private(set) var text = ""
    /// Запрос модели, который поле уже знает: сама отправила или показала. Другой запрос у модели — значит, его сменили
    /// не из поля («+», возврат вида раздела), и поле показывает его.
    private var seen = ""
    private var pending: Task<Void, Never>?
    private var made: Binding<String>?

    /// Привязка для поля поиска. Одна и та же на все отрисовки раздела: новую привязку на каждую отрисовку SwiftUI
    /// считает изменением и заново настраивает поле поиска в панели инструментов (на 1000 профилей — 15–20 мс на
    /// каждую перерисовку раздела). Новая привязка делается, только когда запрос сменили не из поля: по ней поле
    /// узнаёт, что текст в нём надо заменить.
    func binding(for model: ProfilesModel) -> Binding<String> {
        if model.query != seen { follow(model.query) }
        if let made { return made }
        // weak, а не unowned: система может спросить поле уже после ухода из раздела — тогда пусто и без действия.
        let b = Binding<String>(get: { [weak self, weak model] in
                                    guard let self, let model else { return "" }
                                    return self.shown(modelQuery: model.query)
                                },
                                set: { [weak self, weak model] in
                                    guard let self, let model else { return }
                                    self.typed($0, model: model)
                                })
        made = b
        return b
    }

    /// Человек изменил текст в поле.
    func typed(_ new: String, model: ProfilesModel) {
        guard new != text else { return }
        text = new
        pending?.cancel()
        pending = nil
        guard new != model.query else { seen = new; return }
        guard !new.isEmpty else { send(new, to: model); return }   // стёрли — без задержки
        // Пока набор ждёт, запрос могли поставить заново тем же значением («+» при пустом поиске очищает пустой):
        // модель при этом не меняется, и `follow` никто не зовёт — узнаём по номеру присваивания.
        let stamp = model.queryStamp
        pending = Task { @MainActor [weak self, weak model] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled, let self, let model, self.text == new else { return }
            self.pending = nil
            guard model.queryStamp == stamp else { self.seen = model.query; self.text = model.query; self.made = nil; return }
            self.send(new, to: model)
        }
    }

    /// Что показать в поле при отрисовке раздела: набранное, а если запрос сменила сама модель — её запрос.
    func shown(modelQuery: String) -> String {
        if modelQuery != seen { follow(modelQuery) }
        return text
    }

    /// Запрос сменился не из поля: поле показывает его, недошедший набор отменяется.
    func follow(_ query: String) {
        guard query != seen || query != text else { return }
        pending?.cancel()
        pending = nil
        seen = query
        if text != query { text = query; made = nil }
    }

    private func send(_ query: String, to model: ProfilesModel) {
        seen = query
        if model.query != query { model.query = query }
    }
}
