import SwiftUI

/// Сценка «Попробовать на примере»: слева нарисованный магазин (потом — три профиля), справа шаги, снизу — что делать сейчас.
/// Всё нажимается мышью или клавишей Ввод; Esc закрывает.
struct ScenarioLessonView: View {
    @ObservedObject var lesson: ScenarioLesson
    /// «Записать свой сценарий»: раздел сам закроет сценку.
    let record: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size = CGSize(width: 860, height: 520)

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Как работают сценарии").font(.title3.weight(.semibold))
                Spacer()
                Text("Это рисунок: ничего не открывается и не сохраняется").font(.callout).foregroundStyle(.secondary)
                IconButton("Закрыть", "xmark") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            HStack(spacing: 0) {
                stage.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .underPageBackgroundColor).opacity(0.35))
                Divider()
                LessonSteps(lesson: lesson).frame(width: 280)
            }
            Divider()
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: lesson.phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: lesson.runs)
        .onAppear { lesson.typesAtOnce = reduceMotion }
        .onDisappear { lesson.stop() }
        .onChange(of: lesson.hint) { _, new in AccessibilityNotification.Announcement(new).post() }
    }

    @ViewBuilder private var stage: some View {
        if lesson.phase.isReplay {
            HStack(spacing: 12) {
                ForEach(Array(lesson.runs.enumerated()), id: \.element.id) { i, r in LessonProfile(run: r, icon: ScenarioLesson.icons[i]) }
            }
        } else {
            LessonShop(lesson: lesson)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(verbatim: lesson.hint).font(.title3).wrapped()
            Spacer(minLength: 12)
            if lesson.phase == .finished {
                Button("Ещё раз") { lesson.restart() }
                Button("Записать свой сценарий") { record() }.keyboardShortcut(.defaultAction)
            } else if let title = lesson.button {
                Button(title) { lesson.press() }.keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 20)
        .frame(height: 76)
    }
}

/// Рамка нарисованного окна: три кружка, профиль и адрес.
private struct LessonWindow<Content: View>: View {
    let icon: String, name: String
    var showsAddress = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { _ in Circle().fill(.quaternary).frame(width: 8, height: 8) }
                Text(verbatim: "\(icon) \(name)").font(.callout.weight(.medium)).lineLimit(1).padding(.leading, 5)
                Spacer(minLength: 0)
                if showsAddress {
                    Text(verbatim: "shop.example").font(.callout).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 2).background(.quaternary.opacity(0.6), in: Capsule())
                }
            }
            .padding(.horizontal, 10).frame(height: 32)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }
}

/// Большое окно «Учебный магазин»: нажимать нужно то, что обведено.
private struct LessonShop: View {
    @ObservedObject var lesson: ScenarioLesson

    var body: some View {
        LessonWindow(icon: ScenarioLesson.icons[0], name: String(localized: "Профиль \(1)"), showsAddress: true) {
            VStack(alignment: .leading, spacing: 18) {
                Label("Учебный магазин", systemImage: "bag").font(.title2.weight(.semibold))
                HStack(spacing: 10) {
                    Button { lesson.press() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            Text(verbatim: lesson.typed.isEmpty ? ScenarioLesson.fieldName : lesson.typed + (lesson.isTyping ? "|" : ""))
                                .foregroundStyle(lesson.typed.isEmpty ? .secondary : .primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).frame(height: 32)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .modifier(LessonTarget(isOn: lesson.phase == .field && !lesson.isTyping, radius: 7))
                    .accessibilityLabel(Text(verbatim: ScenarioLesson.fieldName)).accessibilityValue(Text(verbatim: lesson.typed))
                    Button { lesson.press() } label: { LessonKey(ScenarioLesson.findName) }
                        .modifier(LessonTarget(isOn: lesson.phase == .find, radius: 7))
                }
                if lesson.phase.rawValue >= ScenarioLesson.Phase.favorite.rawValue {
                    HStack(spacing: 14) {
                        LessonGood(size: 130)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Кроссовки беговые").font(.headline)
                            Text("4 990 ₽").foregroundStyle(.secondary)
                            Button { lesson.press() } label: {
                                LessonKey(ScenarioLesson.favoriteName, symbol: lesson.phase == .favorite ? "heart" : "heart.fill")
                            }
                            .modifier(LessonTarget(isOn: lesson.phase == .favorite, radius: 7))
                        }
                        Spacer(minLength: 0)
                    }
                    .transition(.opacity)
                } else {
                    // Полка до поиска: просто товары, чтобы было похоже на магазин.
                    HStack(spacing: 14) {
                        ForEach(["tshirt", "backpack", "eyeglasses", "umbrella"], id: \.self) { s in
                            Image(systemName: s).font(.title).foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity).frame(height: 130).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
            .padding(20)
        }
    }
}

private struct LessonKey: View {
    let title: String
    var symbol: String?
    init(_ title: String, symbol: String? = nil) { self.title = title; self.symbol = symbol }

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).foregroundStyle(symbol == "heart.fill" ? Color.pink : Color.primary) }
            Text(verbatim: title)
        }
        .padding(.horizontal, 14).frame(height: 32)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
    }
}

private struct LessonGood: View {
    let size: CGFloat
    var body: some View {
        Image(systemName: "shoe.fill").font(.system(size: size * 0.42)).foregroundStyle(Color.accentColor)
            .frame(width: size, height: size).background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
    }
}

/// Куда нажать: рамка, которая дышит (без движения — просто рамка). Остальное в сценке не нажимается.
private struct LessonTarget: ViewModifier {
    let isOn: Bool, radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var wide = false

    func body(content: Content) -> some View {
        content
            .buttonStyle(.hitPlain)
            .allowsHitTesting(isOn)
            .keyboardShortcut(isOn ? .defaultAction : nil)
            .overlay {
                if isOn {
                    RoundedRectangle(cornerRadius: radius + 3).stroke(Color.accentColor, lineWidth: 3)
                        .padding(wide ? -6 : -3).opacity(wide ? 0.55 : 1)
                        .allowsHitTesting(false)
                        .onAppear {
                            wide = false
                            guard !reduceMotion else { return }
                            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { wide = true }
                        }
                }
            }
    }
}

/// Маленькое окно профиля во время повтора.
private struct LessonProfile: View {
    let run: ScenarioRun
    let icon: String

    var body: some View {
        VStack(spacing: 8) {
            LessonWindow(icon: icon, name: run.name) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        Text(verbatim: run.step >= 1 ? ScenarioLesson.query : "").lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.callout).padding(.horizontal, 7).frame(height: 24)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
                    .overlay(ring(1, 5))
                    Text(verbatim: ScenarioLesson.findName).font(.callout).padding(.horizontal, 10).frame(height: 24)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(ring(2, 5))
                    if run.state == .human {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Введите пароль", systemImage: "lock.fill").font(.callout.weight(.medium)).lineLimit(1)
                            Text(verbatim: "••••••|").foregroundStyle(.secondary).padding(.horizontal, 7)
                                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                        }
                        .padding(8)
                        .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 7))
                    } else if run.step >= 2 {
                        HStack(spacing: 8) {
                            LessonGood(size: 48)
                            Image(systemName: run.step >= 3 ? "heart.fill" : "heart").font(.title2)
                                .foregroundStyle(run.step >= 3 ? Color.pink : Color.secondary)
                                .padding(4).overlay(ring(3, 6))
                        }
                    }
                }
                .padding(10)
            }
            .opacity(run.state == .waiting ? 0.55 : 1)
            .frame(maxHeight: 210)
            Label { Text(verbatim: run.title) } icon: { Image(systemName: run.state.symbol).foregroundStyle(run.state.color) }
                .font(.callout).lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(run.name): \(run.title)"))
    }

    /// Обводка того, что Kaban делает прямо сейчас.
    @ViewBuilder private func ring(_ step: Int, _ radius: CGFloat) -> some View {
        if run.state == .running, run.step == step { RoundedRectangle(cornerRadius: radius).stroke(Color.accentColor, lineWidth: 2) }
    }
}

/// Правая часть сценки: то же, что человек увидит в разделе, — «Идёт запись» и шаги.
private struct LessonSteps: View {
    @ObservedObject var lesson: ScenarioLesson

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if lesson.phase.isRecording {
                Label { Text("Идёт запись") } icon: { Image(systemName: "record.circle").foregroundStyle(.red) }.font(.headline)
            } else if lesson.phase.isReplay {
                Label("Kaban повторяет", systemImage: "repeat").font(.headline)
            } else {
                Label("Ваш сценарий", systemImage: ControlPane.scenarios.systemImage).font(.headline)
            }
            if lesson.steps.isEmpty {
                Text("Здесь появятся шаги: всё, что вы сделаете в окне слева").foregroundStyle(.secondary).wrapped()
            }
            ForEach(Array(lesson.steps.enumerated()), id: \.element.id) { n, s in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "\(n + 1)").foregroundStyle(.secondary).monospacedDigit()
                    Image(systemName: s.symbol).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: s.title).wrapped()
                        if !s.text.isEmpty { Text(verbatim: s.text).font(.callout).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
                .background(Color.accentColor.opacity(isCurrent(n) ? 0.18 : 0.05), in: RoundedRectangle(cornerRadius: 7))
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
            Spacer(minLength: 0)
            Label("Пароли, коды и данные карт не записываются", systemImage: "lock").font(.callout).foregroundStyle(.secondary).wrapped()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func isCurrent(_ n: Int) -> Bool {
        guard lesson.phase == .replay || lesson.phase == .human else { return !lesson.phase.isReplay && n == lesson.steps.count - 1 }
        return lesson.runs[lesson.current].step == n + 1
    }
}
