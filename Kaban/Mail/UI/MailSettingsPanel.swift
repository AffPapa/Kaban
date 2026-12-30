// Почта, экран (ML5): панель «Настройки» раздела — период обхода, место на диске, честные строки о том, что почта делает и чего нет.
import SwiftUI

@MainActor
final class MailSettingsModel: ObservableObject {
    /// Период обхода, минут; 0 — только вручную.
    static let rounds = [5, 10, 15, 30, 0]

    let model: MailModel
    @Published var round: Int { didSet { if round != oldValue { model.engine.roundMinutes = round } } }
    @Published private(set) var bytes: Int64?
    @Published private(set) var isClearing = false

    init(model: MailModel) {
        self.model = model
        round = model.engine.roundMinutes
    }

    /// Сколько занимает почта: скачанные письма и файл указателей.
    func measure() async {
        let bodies = ((try? await model.storage.bodies.sizes()) ?? [:]).values.reduce(0, +)
        let index = (try? FileManager.default.attributesOfItem(atPath: model.storage.index.paths.indexFile.path)[.size] as? NSNumber)?.int64Value ?? 0
        bytes = bodies + index
    }

    /// «Очистить скачанные письма»: стираются тексты писем на этом Mac. Список писем и ящики остаются; на сервере ничего не меняется,
    /// текст скачается заново при открытии письма.
    func clear() async {
        isClearing = true
        defer { isClearing = false }
        var number = 0
        while let page = try? await model.storage.index.page(MailQuery(), number: number) {
            try? await model.storage.bodies.delete(page.rows.map(\.key))
            if !page.hasMore { break }
            number += 1
        }
        await measure()
    }
}

struct MailSettingsPanel: View {
    @StateObject private var settings: MailSettingsModel
    @State private var asking = false

    init(model: MailModel) { _settings = StateObject(wrappedValue: MailSettingsModel(model: model)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SettingRow("Проверять почту", note: MailWords.roundNote) {
                    Picker("", selection: $settings.round) {
                        ForEach(MailSettingsModel.rounds, id: \.self) { Text(verbatim: MailWords.round($0)).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                Divider()
                SettingRow("Место на диске", note: MailWords.diskNote) {
                    HStack(spacing: 10) {
                        Text(verbatim: settings.bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "…")
                            .monospacedDigit().foregroundStyle(.secondary)
                        if settings.isClearing { ProgressView().controlSize(.small) }
                        Button(MailWords.clearBodies) { asking = true }.disabled(settings.isClearing)
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    fact("eye", MailWords.factReadOnly)
                    fact("calendar", MailWords.factMonth)
                    fact("externaldrive", MailWords.factBackup)
                }
            }
            .padding(16).frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await settings.measure() }
        .confirmationDialog(MailWords.clearQuestion, isPresented: $asking) {
            Button(MailWords.clearBodies, role: .destructive) { Task { await settings.clear() } }
        } message: { Text(verbatim: MailWords.clearNote) }
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true).lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
