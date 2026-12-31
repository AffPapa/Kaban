// Корзина доступна и из пустого раздела. История доступна и при повреждении текущей рабочей копии.
// Содержимое читаем лишь при вызове. При запирании пульт убирает кнопку вместе с её всплывающим окном.
import SwiftUI

struct DocTrashButton: View {
    let model: DocumentsModel
    let compact: Bool
    @State private var showing = false

    var body: some View {
        Group {
            if compact {
                DocBarButton("trash", "Корзина документов") { showing = true }
            } else {
                Button("Корзина документов") { showing = true }
            }
        }
        .popover(isPresented: $showing) { DocTrashView(model: model, store: model.store) }
    }
}

private struct DocTrashView: View {
    let model: DocumentsModel
    @ObservedObject var store: DocStore
    @State private var items: [DocStore.Removed] = []
    @State private var incomplete = false
    @State private var error = ""
    /// Что человек собрался стереть навсегда: одна строка или весь показанный список. Ждёт подтверждения.
    @State private var erasing: [DocStore.Removed] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Корзина документов").font(.headline)
                Spacer()
                if !items.isEmpty { Button("Очистить корзину…") { erasing = items } }
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Документ и его версии хранятся здесь 30 дней после удаления.").foregroundStyle(.secondary)
            if incomplete {
                Text("Часть корзины недоступна. Проверьте диск и откройте корзину снова.").foregroundStyle(.orange)
            }
            if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
            if items.isEmpty && !incomplete {
                Text("Корзина документов пуста").foregroundStyle(.secondary)
            } else if !items.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(items) { item in
                            HStack {
                                Image(systemName: DocWords.symbol(item.card)).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: item.card.title).lineLimit(1).help(item.card.title)
                                    Text("Хранится до \(item.deletion.deadline.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Восстановить") { restore(item) }
                                    .accessibilityLabel(Text("Восстановить «\(item.card.title)»"))
                                Button("Удалить навсегда…", role: .destructive) { erasing = [item] }
                                    .accessibilityLabel(Text("Удалить навсегда «\(item.card.title)»"))
                            }
                        }
                    }.padding(4)
                }.frame(height: min(310, CGFloat(items.count) * 54))
            }
        }
        .padding(16).frame(width: 560)
        .onChange(of: store.revision, initial: true) { _, _ in refresh() }
        .confirmationDialog(Self.eraseQuestion(erasing), isPresented: Binding(get: { !erasing.isEmpty }, set: { if !$0 { erasing = [] } })) {
            Button(erasing.count == 1 ? String(localized: "Удалить навсегда") : String(localized: "Очистить корзину"), role: .destructive) { erase(erasing) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Документы и их версии будут стёрты с этого Mac. Вернуть их будет нельзя.")
        }
    }

    static func eraseQuestion(_ list: [DocStore.Removed]) -> String {
        if list.count == 1, let one = list.first { return String(localized: "Удалить «\(one.card.title)» навсегда?") }
        return String(localized: "Удалить навсегда все документы из корзины (\(list.count))?")
    }

    private func erase(_ list: [DocStore.Removed]) {
        erasing = []
        error = ""
        if (try? store.erase(list.map(\.deletion))) != true {
            error = String(localized: "Не всё удалось удалить из корзины. Проверьте диск и откройте корзину снова.")
        }
        refresh()
    }

    private func refresh() {
        guard !store.isLocked() else { items = []; dismiss(); return }
        do { (items, incomplete) = try store.removed() }
        catch { items = []; incomplete = true }
    }

    private func restore(_ item: DocStore.Removed) {
        if store.list().count >= DocLimit.count { error = DocWords.failure(DocStoreError.tooMany); return }
        guard store.restore(item.card, deletion: item.deletion) else {
            error = String(localized: "Не удалось вернуть документ. Проверьте диск и срок хранения.")
            refresh()
            return
        }
        dismiss()
        model.open(item.card.id)
    }
}

struct DocHistoryButton: View {
    let model: DocumentsModel
    let card: DocCard
    @State private var showing = false

    var body: some View {
        DocBarButton("clock.arrow.circlepath", "История версий") { showing = true }
            .popover(isPresented: $showing) { DocHistoryView(model: model, store: model.store, card: card) }
    }
}

private struct DocHistoryView: View {
    let model: DocumentsModel
    @ObservedObject var store: DocStore
    let card: DocCard
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [DocVersion] = []
    @State private var copying: DocVersion?
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("История версий").font(.headline)
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Kaban хранит на этом Mac до 20 версий одного документа общим размером до 64 МиБ. Предыдущая версия сохраняется при правке не чаще раза в 5 минут.")
                .font(.callout).foregroundStyle(.secondary)
            Text("Версия откроется как отдельная копия. Текущий документ останется без изменений.")
            if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
            if copying != nil { ProgressView("Создаём копию версии…").controlSize(.small) }
            if versions.isEmpty && error.isEmpty {
                Text("Предыдущих версий пока нет").foregroundStyle(.secondary)
            } else if !versions.isEmpty {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(versions) { version in
                            let label = version.date.formatted(date: .abbreviated, time: .standard)
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: label)
                                    Text(verbatim: ByteCountFormatter.string(fromByteCount: version.size, countStyle: .file))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Вернуть как копию") { copying = version }
                                    .accessibilityLabel(Text("Вернуть версию от \(label) как копию"))
                                    .disabled(copying != nil)
                            }
                        }
                    }.padding(4)
                }.frame(height: min(310, CGFloat(versions.count) * 54))
            }
        }
        .padding(16).frame(width: 450)
        .onChange(of: store.revision, initial: true) { _, _ in
            guard !store.isLocked() else { versions = []; dismiss(); return }
            do { versions = try store.versions(card.id) }
            catch { versions = []; self.error = String(localized: "Не удалось прочитать историю версий. Проверьте диск.") }
        }
        .task(id: copying) {
            guard let copying else { return }
            do {
                let id = try await store.copyVersion(copying, of: card.id)
                dismiss()
                model.open(id)
            } catch is CancellationError {
                return
            } catch {
                self.copying = nil
                self.error = error as? DocFileError == .damaged
                    ? String(localized: "Версия повреждена или уже недоступна. Выберите другую.")
                    : DocWords.failure(error)
            }
        }
    }
}
