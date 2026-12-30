// Темп прогрева: паузы, прокрутка, переходы и подбор сайтов под страну.
import AppKit
import SwiftUI

/// Переходы по ссылкам и паузы на странице — три числа, которые прячутся за «Темпом».
struct RobotTiming: Equatable, Sendable {
    var depth: Int
    var minDwell: Int
    var maxDwell: Int

    init(depth: Int, minDwell: Int, maxDwell: Int) {
        self.depth = min(2, max(0, depth))
        self.minDwell = max(0, minDwell)
        self.maxDwell = max(self.minDwell, maxDwell)
    }

    init(_ p: RobotPreset) { self.init(depth: p.depth, minDwell: p.minDwell, maxDwell: p.maxDwell) }
}

/// «Темп» прогрева вместо трёх чисел: «Обычно» — как задумано в наборе сайтов, «Бережно» — дольше и глубже, «Быстро» — коротко.
enum RobotTempo: String, CaseIterable, Identifiable, Sendable {
    case careful, normal, fast
    var id: String { rawValue }

    var title: String {
        switch self {
        case .careful: String(localized: "Бережно")
        case .normal: String(localized: "Обычно")
        case .fast: String(localized: "Быстро")
        }
    }

    var help: String {
        switch self {
        case .careful: String(localized: "Дольше на каждом сайте и больше кликов по ссылкам — больше похоже на человека")
        case .normal: String(localized: "Как задумано для этих сайтов")
        case .fast: String(localized: "Коротко, без кликов по ссылкам")
        }
    }

    func timing(for base: RobotTiming) -> RobotTiming {
        switch self {
        case .normal: return base
        case .careful: return RobotTiming(depth: base.depth + 1, minDwell: max(6, (base.minDwell * 3 + 1) / 2), maxDwell: max(20, (base.maxDwell * 3 + 1) / 2))
        case .fast: return RobotTiming(depth: 0, minDwell: max(1, base.minDwell / 2), maxDwell: max(3, base.maxDwell / 3))
        }
    }

    func apply(_ p: RobotPreset) -> RobotPreset {
        var out = p
        let t = timing(for: RobotTiming(p))
        out.depth = t.depth; out.minDwell = t.minDwell; out.maxDwell = t.maxDwell
        return out
    }
}

/// Набор сайтов под страну прокси: Россия и СНГ → «Прогрев (Россия и СНГ)», иначе — «Общий прогрев (мир)».
enum RobotRegion {
    /// Страны, где «ya.ru, mail.ru, ozon» — обычные сайты. Украины и Грузии нет: там эти сайты закрыты или чужие.
    static let cis: Set<String> = ["RU", "BY", "KZ", "UZ", "KG", "TJ", "AM", "AZ", "MD", "TM"]

    /// Встроенный набор под страны профилей: большинство (по известной стране) решает. Страна прокси — с последней проверки;
    /// профиль без прокси идёт с адреса этого Mac — для него берём регион системы.
    @MainActor
    static func suggestedPreset(for ids: [UUID], localRegion: String? = Locale.current.region?.identifier) -> RobotPreset {
        let app = BrowserApp.shared
        let codes: [String] = ids.compactMap { id in
            guard let p = app.profiles.profile(id) else { return nil }
            guard let pid = p.proxyID else { return localRegion?.uppercased() }
            let c = app.proxies.proxy(pid)?.lastCountryCode.uppercased() ?? ""
            return c.isEmpty ? nil : c
        }
        return preset(forCountries: codes, fallback: localRegion)
    }

    static func preset(forCountries codes: [String], fallback: String?) -> RobotPreset {
        let world = RobotPreset.builtins[0], ru = RobotPreset.builtins[1]
        if codes.isEmpty { return cis.contains(fallback?.uppercased() ?? "") ? ru : world }
        let local = codes.filter { cis.contains($0.uppercased()) }.count
        return local * 2 > codes.count ? ru : world
    }
}

/// Короткий лист «Прогреть N профилей» из таблицы профилей — без перехода в раздел «Прогрев».
struct RobotWarmSheet: View {
    let profiles: [UUID]
    let done: () -> Void
    @State private var presetID: UUID?
    @State private var tempo: RobotTempo = .normal

    init(profiles: [UUID], done: @escaping () -> Void) {
        self.profiles = profiles
        self.done = done
        _presetID = State(initialValue: RobotRegion.suggestedPreset(for: profiles).id)
    }

    private var presets: [RobotPreset] { RobotQueue.shared.presets() }
    private var chosen: RobotPreset? { presets.first { $0.id == presetID }.map(tempo.apply) }
    private var direct: Int { RobotSetupModel.directProfiles(profiles).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Прогреть профили: \(profiles.count)")).sheetTitle()
            Form {
                Picker("Какие сайты", selection: $presetID) {
                    ForEach(presets) { p in Text(p.name).tag(Optional(p.id)) }
                }
                Picker("Темп", selection: $tempo) {
                    ForEach(RobotTempo.allCases) { t in Text(t.title).tag(t) }
                }
                .pickerStyle(.segmented)
                .help(tempo.help)
            }
            .formStyle(.columns)
            VStack(alignment: .leading, spacing: 4) {
                if let p = chosen, let t = RobotSetupModel.estimateText(profiles: profiles.count, preset: p) {
                    Text(t).monospacedDigit()
                }
                if direct > 0 {
                    Text("Без прокси: \(direct) — пойдут с IP этого Mac.").foregroundStyle(.orange)
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            SheetButtons("Запустить", ready: chosen != nil && !profiles.isEmpty, cancel: done, action: run) {
                Button("Очередь и расписание…") { done(); RobotWindow.openSection(profiles: profiles) }.buttonStyle(.hitLink)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func run() {
        guard let p = chosen else { return }
        let parent = ControlCenter.window
        guard RobotWindow.confirmDirect(profiles) else { return }
        RobotQueue.shared.enqueue(profiles: profiles, preset: p)
        done()
        Toast.show("Прогрев запущен: профилей \(profiles.count)", in: parent)
    }
}
