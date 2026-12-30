import SwiftUI

/// Готовые примеры: человек вписывает только адрес и текст, шаги складываются сами. Рассылочных примеров нет намеренно.
enum ScenarioExample: String, CaseIterable, Identifiable {
    case signedIn, signIn, readPage, visitSites
    var id: String { rawValue }

    /// Сколько сайтов помещается в один обход: по четыре шага на сайт.
    static let maxSites = Scenario.maxSteps / 4

    /// Карточка примера.
    private var card: (title: String, symbol: String, detail: String) {
        switch self {
        case .signedIn: (String(localized: "Проверить, что вход жив"), "person.crop.circle.badge.checkmark", String(localized: "Откроет сайт и найдёт текст, который видно только после входа. Где не нашёл, там и вышли из аккаунта."))
        case .signIn: (String(localized: "Войти самому в каждом профиле"), "key.fill", String(localized: "Откроет страницу входа по очереди в каждом профиле и подождёт, пока вы войдёте."))
        case .readPage: (String(localized: "Просмотреть страницу"), "eye", String(localized: "Откроет страницу, прочтёт и пролистает её до конца."))
        case .visitSites: (String(localized: "Обойти несколько сайтов"), "globe", String(localized: "Откроет сайты один за другим, на каждом задержится и пролистает."))
        }
    }
    var title: String { card.title }
    var symbol: String { card.symbol }
    var detail: String { card.detail }

    /// Адреса из поля: по одному в строке, `https://` можно не писать.
    static func addresses(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { $0.contains("://") ? String($0) : "https://" + $0 }
    }

    enum Outcome: Equatable { case made(Scenario), problem(String) }

    /// Сценарий из ответов человека или что в них поправить. В список сценариев сам не пишет.
    func make(address: String, text: String) -> Outcome {
        let list = Self.addresses(address)
        guard let first = list.first else { return .problem(String(localized: "Напишите адрес сайта")) }
        if let bad = list.first(where: { Scenario.address($0)?.host?.contains(".") != true }) { return .problem(String(localized: "Не похоже на адрес сайта: \(bad)")) }
        if list.contains(where: Scenario.carriesLoginSecret) { return .problem(Scenario.secretAddressProblem) }
        if self != .visitSites, list.count > 1 { return .problem(String(localized: "Здесь нужен один адрес, без пробелов")) }
        let open = ScenarioStep(.open, text: first)
        let steps: [ScenarioStep]
        switch self {
        case .signedIn:
            let mark = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if mark.isEmpty { return .problem(String(localized: "Напишите, какого текста ждать")) }
            steps = [open, ScenarioStep(.wait, text: mark)]
        case .signIn: steps = [open, ScenarioStep(.human, value: "pwd")]
        case .readPage: steps = [open, ScenarioStep(.pause, seconds: 5), ScenarioStep(.scroll, y: 0.4), ScenarioStep(.pause, seconds: 6), ScenarioStep(.scroll, y: 1), ScenarioStep(.pause, seconds: 3)]
        case .visitSites:
            if list.count > Self.maxSites { return .problem(String(localized: "В один сценарий помещается сайтов: \(Self.maxSites)")) }
            steps = list.flatMap { [ScenarioStep(.open, text: $0), ScenarioStep(.pause, seconds: 6), ScenarioStep(.scroll, y: 0.6), ScenarioStep(.pause, seconds: 4)] }
        }
        let host = Scenario.address(first)?.host ?? ""
        return .made(Scenario(name: "\(title): \(host)", steps: steps))
    }
}

/// Лист примера: что он делает и одно-два поля.
struct ScenarioExampleSheet: View {
    let example: ScenarioExample
    let model: ScenarioPaneModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label { Text(verbatim: example.title).font(.title3.weight(.semibold)) } icon: { Image(systemName: example.symbol).foregroundStyle(Color.accentColor) }
            Text(verbatim: example.detail).foregroundStyle(.secondary).wrapped()
            if example == .visitSites {
                Text("Адреса, по одному в строке")
                TextEditor(text: $address).font(.body).frame(height: 110).padding(4)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                    .accessibilityLabel("Адреса, по одному в строке")
            } else {
                Text("Адрес сайта")
                TextField("example.com", text: $address).textFieldStyle(.roundedBorder).accessibilityLabel("Адрес сайта")
            }
            if example == .signedIn {
                Text("Текст, который видно только после входа")
                TextField("Например, имя аккаунта или «Выйти»", text: $text).textFieldStyle(.roundedBorder)
            }
            if let problem { Text(verbatim: problem).foregroundStyle(.orange).wrapped() }
            SheetButtons("Создать сценарий", cancel: { dismiss() }, action: create)
        }
        .padding(20)
        .frame(width: 440)
    }

    private func create() {
        switch example.make(address: address, text: text) {
        case .problem(let p): problem = p
        case .made(let s): dismiss(); model.created(s)
        }
    }
}
