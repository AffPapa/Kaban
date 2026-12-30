import Foundation

/// Сравнение и слияние правок профиля: карточка не затирает то, что поменяли снаружи (группа, прокси, время запуска).
enum ProfileMerge {
    /// Отпечатки равны по смыслу (разная запись JSON или пустой = «настоящий» не считаются правкой).
    static func sameFingerprint(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let ca = FingerprintConfig.decode(a), cb = FingerprintConfig.decode(b)
        if a.isEmpty { return cb?.mode == .real }
        if b.isEmpty { return ca?.mode == .real }
        return ca != nil && ca == cb
    }

    /// Поля, которые правятся в карточке, совпадают.
    static func sameEditable(_ a: Profile, _ b: Profile) -> Bool {
        ProfileFieldSet.sameSimple(a, b) && ProfileFieldSet.sameApply(a, b)
    }

    /// Взять свежий профиль из базы и наложить только те поля, которые пользователь поменял относительно `base`.
    static func merge(base: Profile, draft: Profile, current: Profile) -> Profile {
        var out = current
        ProfileFieldSet.takeChanged(ProfileFieldSet.simple + ProfileFieldSet.applyPlain, from: draft, base: base, into: &out)
        if !sameFingerprint(draft.fingerprintJSON, base.fingerprintJSON) { out.fingerprintJSON = draft.fingerprintJSON }
        // Без прокси режим сети — тоже правка карточки («Без прокси» у профиля, который ждал прокси): берётся, если
        // прокси не появился снаружи.
        if out.proxyID == nil, draft.proxyID == nil, base.proxyID == nil, draft.netMode != base.netMode { out.netMode = draft.netMode }
        return out
    }

    /// Прокси, защита или отпечаток поменялись — вкладки нужно пересоздать.
    static func needsReapply(_ before: Profile, _ after: Profile) -> Bool {
        before.proxyID != after.proxyID || before.proxyOnly != after.proxyOnly || before.leak != after.leak
            || !sameFingerprint(before.fingerprintJSON, after.fingerprintJSON)
    }
}
