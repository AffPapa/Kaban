import Foundation

/// Скрипт подмены отпечатка. Внедряется в начале документа во все фреймы (WKUserScript, мир страницы)
/// и сам переносится в воркеры и в фреймы, созданные скриптом. Код — в `ShieldScript.core`.
enum FingerprintScript {
    static func source(_ c: FingerprintConfig) -> String? {
        guard let json = configJSON(c) else { return nil }
        return ShieldScript.make(fingerprintJSON: json, leakJSON: nil)
    }

    static func configJSON(_ c: FingerprintConfig) -> String? {
        guard c.isActive else { return nil }
        var cfg: [String: Any] = [
            "seed": c.seed, "w": c.screenWidth, "h": c.screenHeight, "mb": c.menuBar, "dpr": c.dpr,
            "tz": c.timezone, "lang": c.language, "nc": c.noiseCanvas, "na": c.noiseAudio, "nw": c.noiseWebGL,
        ]
        // Число ядер подменяется только при ручной настройке. В «Авто» остаётся настоящее: в воркерах на сайтах
        // со строгой CSP подмены нет, и другое число в окне стало бы расхождением.
        if c.mode == .custom, c.cores != MacModel.realCores { cfg["cores"] = c.cores }
        if let lat = c.geoLat, let lon = c.geoLon { cfg["lat"] = lat; cfg["lon"] = lon }
        guard let data = try? JSONSerialization.data(withJSONObject: cfg, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return json
    }
}
