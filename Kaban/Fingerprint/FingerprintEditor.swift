import SwiftUI

/// Вкладка «Защита» под полем прокси: утечки и отпечаток строками состояния, ручная правка — под «Дополнительно».
/// Режим на виду — два варианта: «Защита» и «Настоящий». «Свой» включается сам, когда человек правит любое поле
/// отпечатка руками, и виден третьим вариантом, только пока он включён.
struct FingerprintEditor: View {
    @Binding var profile: Profile
    @State private var c: FingerprintConfig
    @State private var more = false
    /// Открыть «Дополнительно» сразу (снимки для проверки глазами).
    @Environment(\.protectionMoreOpen) private var moreOpen

    init(profile: Binding<Profile>) {
        _profile = profile
        let p = profile.wrappedValue
        // Пустой отпечаток бывает только у старых профилей и «Личного» — для них это «Настоящий» (честно показываем).
        // В базу при этом ничего не пишется, пока человек сам не поменяет режим.
        var cfg = FingerprintConfig.decode(p.fingerprintJSON)
            ?? FingerprintGenerator.make(seed: FingerprintGenerator.randomSeed(), proxy: BrowserApp.shared.proxies.proxy(p.proxyID))
        if p.fingerprintJSON.isEmpty { cfg.mode = .real }
        _c = State(initialValue: cfg)
    }

    var body: some View {
        let proxy = BrowserApp.shared.proxies.proxy(profile.proxyID)
        Section {
            Picker("Маскировка", selection: modeBinding) {
                ForEach(modes, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(c.mode.help).font(.caption).foregroundStyle(.secondary)
            leakLine(proxy)
            deviceLine
        }
        // К общим — предупреждения режима «Вручную»: экран меньше окна, язык разойдётся с заголовком запроса.
        let warns = ManualMask.merged(FingerprintGenerator.warnings(c, proxy: proxy, leak: profile.leak), config: c, profileID: profile.id)
        if !warns.isEmpty {
            Section("Что может заметить сайт") {
                ForEach(warns, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
        }
        Section {
            DisclosureRow("Дополнительно", isExpanded: $more) { advanced }
        }
        .onChange(of: c) { _, v in profile.fingerprintJSON = v.json }
        .onAppear { if moreOpen { more = true } }
    }

    // MARK: Режим

    /// «Свой» в выборе только тогда, когда он уже включён (сам, после ручной правки).
    private var modes: [FingerprintMode] { c.mode == .custom ? [.protect, .real, .custom] : [.protect, .real] }

    private var modeBinding: Binding<FingerprintMode> {
        Binding(get: { c.mode }, set: { mode in
            guard mode != c.mode else { return }
            // Включили «Авто» — устройство сразу подбирается под прокси (автомат «Маскировка сама»).
            if mode == .protect { DeviceAutomat.enableAuto(&c, proxy: BrowserApp.shared.proxies.proxy(profile.proxyID)) }
            else { c.mode = mode }
        })
    }

    /// Ручная правка поля отпечатка: из «Защиты» режим сам становится «Своим».
    private func manual<T: Equatable>(_ kp: WritableKeyPath<FingerprintConfig, T>) -> Binding<T> {
        Binding(get: { c[keyPath: kp] }, set: { v in FingerprintEdit.set(&c, kp, v) })
    }

    // MARK: Строки состояния

    /// «Защищено: звонки из браузера, подсказки DNS… · Изменить» вместо пяти переключателей.
    @ViewBuilder private func leakLine(_ proxy: ProxyRecord?) -> some View {
        let s = ProtectionSummary.leaks(profile.leak, hasProxy: proxy != nil)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: s.icon).foregroundStyle(s.tone.color).accessibilityHidden(true)
            Text(s.text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Изменить") { withAnimation(.snappy) { more = true } }
                .buttonStyle(.hitLink)
                .accessibilityLabel(Text("Изменить защиту от утечек"))
        }
    }

    /// «Устройство подобрано само: Германия, Europe/Berlin · Вернуть» — одна строка, одна кнопка.
    /// Ручной выбор пояса и места — под «Дополнительно».
    private var deviceLine: some View {
        var shown = profile
        shown.fingerprintJSON = c.json
        return DeviceAutoLineView(profile: shown) { json in
            if let next = FingerprintConfig.decode(json) { c = next }
        }
    }

    // MARK: Дополнительно

    @ViewBuilder private var advanced: some View {
        Group {
            Text("Защита от утечек").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            Toggle("Звонки из браузера — не выдавать настоящий адрес", isOn: $profile.leak.blockWebRTC)
            Toggle("Убирать подсказки DNS", isOn: $profile.leak.stripDNSPrefetch)
            Toggle("Отключить WebTransport", isOn: $profile.leak.blockWebTransport)
            Toggle("Не входить на сайты по ключу доступа (Touch ID)", isOn: $profile.leak.blockWebAuthn)
                .help("Выключите, если входите на сайт по ключу доступа (Touch ID) — но тогда сайт может узнать этот Mac")
            // Выключить — защита работает и у профиля без прокси (например, VPN на всём Mac).
            Toggle("Защищать от утечек только когда есть прокси", isOn: $profile.leak.auto)
        }
        if c.isActive {
            Group {
                Text("Устройство").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                Picker("Модель Mac", selection: Binding(get: { c.modelID }, set: { FingerprintEdit.setModel(&c, $0) })) {
                    ForEach(MacModel.table) { m in Text("\(m.title) · \(m.width)×\(m.height)").tag(m.id) }
                    if MacModel.find(c.modelID) == nil { Text("Свой экран").tag(c.modelID) }
                }
                HStack {
                    TextField("Ширина", value: manual(\.screenWidth), format: .number.grouping(.never))
                    Text(verbatim: "×")
                    TextField("Высота", value: manual(\.screenHeight), format: .number.grouping(.never))
                        .labelsHidden()
                }
                Picker("Плотность экрана", selection: manual(\.dpr)) { Text("Retina (2×)").tag(2.0); Text("Обычный (1×)").tag(1.0) }
                Picker("Ядер процессора", selection: manual(\.cores)) { Text(verbatim: "4").tag(4); Text(verbatim: "8").tag(8) }
                if let note = FingerprintNotes.cores(c) {
                    Text(note).note(.orange)
                }
            }
            Group {
                Text("Место и язык").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                HStack {
                    TextField("Часовой пояс", text: manual(\.timezone), prompt: Text("как в macOS: \(TimeZone.current.identifier)"))
                    Menu("Список") { ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { tz in Button(tz) { manual(\.timezone).wrappedValue = tz } } }
                        .fixedSize()
                }
                TextField("Язык для скриптов", text: manual(\.language), prompt: Text("как в macOS"))
                Text(FingerprintNotes.language).note()
                HStack {
                    TextField("Широта", value: manual(\.geoLat), format: .number.precision(.fractionLength(0...5)))
                    TextField("Долгота", value: manual(\.geoLon), format: .number.precision(.fractionLength(0...5)))
                }
            }
            Group {
                Text("Маскировать").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                Toggle("Рисунки", isOn: manual(\.noiseCanvas))
                Toggle("Звук", isOn: manual(\.noiseAudio))
                Toggle("3D-графику", isOn: manual(\.noiseWebGL))
                Button("Новое устройство") {
                    let keep = (c.timezone, c.language, c.geoLat, c.geoLon)
                    c = FingerprintGenerator.make(seed: FingerprintGenerator.randomSeed())
                    (c.timezone, c.language, c.geoLat, c.geoLon) = keep
                }
                .help("Другая модель Mac и другая маскировка — сайты увидят новое устройство")
            }
        }
        Text("Браузер всегда честно называет себя Safari этой версии macOS: чужое имя браузера выдаёт себя сильнее всего. Фоновые скрипты сайта маскируются тоже; на сайтах со строгими правилами безопасности они видят настоящие пояс и язык — тогда в адресной строке значок. Фоновые службы сайтов в профиле с прокси или маскировкой выключены.")
            .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
    }
}

private struct ProtectionMoreOpenKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// «Дополнительно» на вкладке «Защита» открыто сразу.
    var protectionMoreOpen: Bool {
        get { self[ProtectionMoreOpenKey.self] }
        set { self[ProtectionMoreOpenKey.self] = newValue }
    }
}

/// Ручная правка отпечатка: любое поле, тронутое руками, переводит «Защиту» в «Свой» (сайт видит то, что задал человек).
enum FingerprintEdit {
    static func set<T: Equatable>(_ c: inout FingerprintConfig, _ kp: WritableKeyPath<FingerprintConfig, T>, _ v: T) {
        guard c[keyPath: kp] != v else { return }
        c[keyPath: kp] = v
        if c.mode == .protect { c.mode = .custom }
    }

    static func setModel(_ c: inout FingerprintConfig, _ id: String) {
        guard id != c.modelID, let m = MacModel.find(id) else { return }
        c.apply(model: m)
        if c.mode == .protect { c.mode = .custom }
    }
}

/// Тексты строк состояния вкладки «Защита» — чистая логика, проверяется тестами.
@MainActor
enum ProtectionSummary {
    enum Tone: Equatable {
        case ok, warn, neutral
        var color: Color { switch self { case .ok: .green; case .warn: .orange; case .neutral: .secondary } }
    }

    struct Line: Equatable {
        let text: String
        let tone: Tone
        var icon: String { switch tone { case .ok: "checkmark.shield.fill"; case .warn: "exclamationmark.shield.fill"; case .neutral: "shield" } }
    }

    /// Защита от утечек: что включено и что выключено — одной строкой.
    static func leaks(_ l: LeakSettings, hasProxy: Bool) -> Line {
        guard hasProxy || !l.auto else {
            return Line(text: String(localized: "Без прокси скрывать нечего — защита от утечек включится сама, когда назначите прокси"), tone: .neutral)
        }
        let items: [(Bool, String)] = [
            (l.blockWebRTC, String(localized: "звонки из браузера")),
            (l.stripDNSPrefetch, String(localized: "подсказки DNS")),
            (l.blockWebTransport, String(localized: "WebTransport")),
            (l.blockWebAuthn, String(localized: "ключи доступа")),
        ]
        let off = items.filter { !$0.0 }.map(\.1)
        if off.isEmpty {
            return Line(text: String(localized: "Защищено от утечек: звонки из браузера, подсказки DNS, WebTransport, ключи доступа"), tone: .ok)
        }
        let list = off.joined(separator: ", ")
        // WebRTC — единственный, который выдаёт настоящий IP; остальное — мягче.
        return Line(text: String(localized: "Выключено: \(list)"), tone: l.blockWebRTC ? .neutral : .warn)
    }
}

/// Пометки под полями «Дополнительно».
enum FingerprintNotes {
    /// Под полем языка: язык автомат не подбирает, и почему его лучше не трогать.
    static var language: String {
        String(localized: "Язык меняется только для скриптов страницы. В запросах сайт всё равно получает язык macOS, и это расхождение заметно. Надёжнее оставить «Как в системе».")
    }

    /// «Вручную», и число ядер не как у этого Mac. nil — пометка не нужна.
    static func cores(_ c: FingerprintConfig, real: Int = MacModel.realCores) -> String? {
        guard c.mode == .custom, c.cores != real else { return nil }
        return String(localized: "Ядер указано \(c.cores), а у этого Mac — \(real): на сайтах со строгими правилами безопасности фоновые скрипты покажут настоящее число")
    }
}
