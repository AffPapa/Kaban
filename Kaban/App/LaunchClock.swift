import AppKit

/// Замер запуска (P3): сколько миллисекунд от рождения процесса до готового первого окна и на что они ушли.
/// Работает только в отладочной сборке и только при `KABAN_LAUNCH_LOG=1` (`scripts/launch-time.sh`): отметки пишутся
/// в `launch.txt` в папке данных проверочной копии, после чего программа выходит сама. Без переменной и в сборке
/// для людей — пустые вызовы.
@MainActor
enum LaunchClock {
    #if !DEBUG
    static func mark(_ name: String) {}
    static func finish() {}
    #else
    static let isOn = ProcessInfo.processInfo.environment["KABAN_LAUNCH_LOG"] == "1"
    private static var marks: [(String, Double)] = []

    /// Миллисекунды от рождения процесса (время берётся у системы: в счёт идёт и загрузка библиотек до `main`).
    private static func sinceBirth() -> Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return 0 }
        let born = info.kp_proc.p_starttime
        var now = timeval(); gettimeofday(&now, nil)
        return Double(now.tv_sec - born.tv_sec) * 1000 + Double(now.tv_usec - born.tv_usec) / 1000
    }

    static func mark(_ name: String) {
        guard isOn else { return }
        marks.append((name, sinceBirth()))
    }

    /// Конец запуска: следующий проход цикла — окно уже нарисовано; записать отметки и выйти.
    static func finish() {
        guard isOn else { return }
        DispatchQueue.main.async {
            mark("первое окно готово")
            var last = 0.0
            let lines = marks.map { name, at -> String in
                defer { last = at }
                return String(format: "%7.0f мс  (+%4.0f)  %@", at, at - last, name)
            }
            try? (lines.joined(separator: "\n") + "\n").write(to: AppPaths.support.appendingPathComponent("launch.txt"), atomically: true, encoding: .utf8)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { exit(0) }
        }
    }
    #endif
}
