import Foundation

/// Схема базы Kaban. Каждая пользовательская запись привязана к профилю (profile_id),
/// кроме общих настроек. Миграции — по номеру user_version, только вперёд.
enum Schema {
    static let migrations: [String] = [
        // v1
        """
        CREATE TABLE IF NOT EXISTS profile_groups(
            id TEXT PRIMARY KEY, name TEXT NOT NULL, color TEXT NOT NULL DEFAULT 'blue',
            sort_order INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS profiles(
            id TEXT PRIMARY KEY,
            store_uuid TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            color TEXT NOT NULL DEFAULT 'blue',
            icon TEXT NOT NULL DEFAULT '🐗',
            group_id TEXT REFERENCES profile_groups(id) ON DELETE SET NULL,
            status TEXT NOT NULL DEFAULT '',
            state TEXT NOT NULL DEFAULT 'active',
            deletion_step INTEGER NOT NULL DEFAULT 0,
            proxy_id TEXT,
            fingerprint_json TEXT NOT NULL DEFAULT '',
            variables_json TEXT NOT NULL DEFAULT '{}',
            handover_json TEXT NOT NULL DEFAULT '{}',
            leak_json TEXT NOT NULL DEFAULT '{}',
            start_url TEXT NOT NULL DEFAULT '',
            note TEXT NOT NULL DEFAULT '',
            shared_bookmarks INTEGER NOT NULL DEFAULT 0,
            sort_order INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            last_opened_at REAL);
        CREATE TABLE IF NOT EXISTS tags(id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE, color TEXT NOT NULL DEFAULT 'gray');
        CREATE TABLE IF NOT EXISTS profile_tags(
            profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
            tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
            PRIMARY KEY(profile_id, tag_id));
        CREATE TABLE IF NOT EXISTS proxies(
            id TEXT PRIMARY KEY, label TEXT NOT NULL, project TEXT NOT NULL DEFAULT '',
            protocol TEXT NOT NULL, host TEXT NOT NULL, port INTEGER NOT NULL,
            username TEXT NOT NULL DEFAULT '', has_password INTEGER NOT NULL DEFAULT 0,
            change_ip_url TEXT NOT NULL DEFAULT '',
            last_ip TEXT NOT NULL DEFAULT '', last_country TEXT NOT NULL DEFAULT '',
            last_country_code TEXT NOT NULL DEFAULT '', last_city TEXT NOT NULL DEFAULT '',
            last_timezone TEXT NOT NULL DEFAULT '', last_lat REAL, last_lon REAL,
            last_latency_ms INTEGER, last_status TEXT NOT NULL DEFAULT 'unchecked',
            last_error TEXT NOT NULL DEFAULT '', last_checked_at REAL,
            sort_order INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS bookmark_folders(
            id TEXT PRIMARY KEY, profile_id TEXT, parent_id TEXT, title TEXT NOT NULL,
            is_favorites INTEGER NOT NULL DEFAULT 0, sort_order INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS bookmarks(
            id TEXT PRIMARY KEY, profile_id TEXT, folder_id TEXT, title TEXT NOT NULL,
            url TEXT NOT NULL, sort_order INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS bookmarks_profile ON bookmarks(profile_id, folder_id, sort_order);
        CREATE TABLE IF NOT EXISTS history(
            id INTEGER PRIMARY KEY AUTOINCREMENT, profile_id TEXT NOT NULL, url TEXT NOT NULL,
            host TEXT NOT NULL DEFAULT '', title TEXT NOT NULL DEFAULT '',
            visit_count INTEGER NOT NULL DEFAULT 1, last_visit REAL NOT NULL,
            UNIQUE(profile_id, url));
        CREATE INDEX IF NOT EXISTS history_recent ON history(profile_id, last_visit DESC);
        CREATE TABLE IF NOT EXISTS site_settings(
            profile_id TEXT NOT NULL, host TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL,
            PRIMARY KEY(profile_id, host, key));
        CREATE TABLE IF NOT EXISTS windows(
            id TEXT PRIMARY KEY, profile_id TEXT NOT NULL, frame TEXT NOT NULL DEFAULT '',
            selected_tab TEXT, sort_order INTEGER NOT NULL DEFAULT 0, sidebar INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS tabs(
            id TEXT PRIMARY KEY, window_id TEXT NOT NULL REFERENCES windows(id) ON DELETE CASCADE,
            profile_id TEXT NOT NULL, group_id TEXT, url TEXT NOT NULL, title TEXT NOT NULL DEFAULT '',
            interaction_state BLOB, pinned INTEGER NOT NULL DEFAULT 0, sort_order INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS tab_groups(
            id TEXT PRIMARY KEY, profile_id TEXT NOT NULL, name TEXT NOT NULL,
            color TEXT NOT NULL DEFAULT 'blue', sort_order INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS tab_group_items(
            id TEXT PRIMARY KEY, group_id TEXT NOT NULL REFERENCES tab_groups(id) ON DELETE CASCADE,
            url TEXT NOT NULL, title TEXT NOT NULL DEFAULT '', sort_order INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS robot_presets(
            id TEXT PRIMARY KEY, name TEXT NOT NULL, urls TEXT NOT NULL, depth INTEGER NOT NULL DEFAULT 0,
            min_dwell INTEGER NOT NULL DEFAULT 4, max_dwell INTEGER NOT NULL DEFAULT 20, builtin INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS robot_runs(
            id TEXT PRIMARY KEY, profile_id TEXT NOT NULL, preset_name TEXT NOT NULL, status TEXT NOT NULL,
            visited INTEGER NOT NULL DEFAULT 0, cookies_before INTEGER NOT NULL DEFAULT 0,
            cookies_after INTEGER NOT NULL DEFAULT 0, log TEXT NOT NULL DEFAULT '', started_at REAL NOT NULL, finished_at REAL);
        CREATE TABLE IF NOT EXISTS logins(
            id TEXT PRIMARY KEY, profile_id TEXT NOT NULL, host TEXT NOT NULL, username TEXT NOT NULL,
            created_at REAL NOT NULL, last_used REAL, UNIQUE(profile_id, host, username));
        CREATE TABLE IF NOT EXISTS messenger_panels(
            id TEXT PRIMARY KEY, profile_id TEXT NOT NULL, title TEXT NOT NULL, url TEXT NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        """,
        // v2 — шаблоны профилей (Kaban/Profiles/Templates): настройки шаблона — JSON, без куки и прокси.
        """
        CREATE TABLE IF NOT EXISTS profile_templates(
            id TEXT PRIMARY KEY, name TEXT NOT NULL, settings_json TEXT NOT NULL DEFAULT '{}',
            is_default INTEGER NOT NULL DEFAULT 0, sort_order INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL);
        """,
        // v3 — страховка переноса убранных «Аккаунтов» (Kaban/Profiles/LegacyAccountsMigration): исходное содержимое
        // столбцов variables_json и handover_json. Сами столбцы остаются (их ждёт версия 1.0), но пишется в них только '{}'.
        // Скрытых значений здесь нет — они жили в Связке ключей. Удалили профиль — страховка уходит вместе с ним.
        """
        CREATE TABLE IF NOT EXISTS legacy_profile_fields(
            id INTEGER PRIMARY KEY AUTOINCREMENT, profile_id TEXT NOT NULL,
            variables_json TEXT NOT NULL DEFAULT '{}', handover_json TEXT NOT NULL DEFAULT '{}', migrated_at REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS legacy_profile_fields_profile ON legacy_profile_fields(profile_id);
        CREATE TRIGGER IF NOT EXISTS legacy_profile_fields_purge AFTER DELETE ON profiles
        BEGIN DELETE FROM legacy_profile_fields WHERE profile_id = OLD.id; END;
        """,
        // v4 — хранение автоматов: режим сети профиля, очередь прогрева, журнал «сделано само».
        // Новые столбцы (profiles.net_mode, profiles.auto_off, windows.held) добавляет `columns[4]` — до этого текста.
        // Поведения здесь нет: только данные и правило «назначили прокси — режим „только через прокси“».
        """
        UPDATE profiles SET net_mode='proxy' WHERE proxy_id IS NOT NULL AND net_mode<>'proxy';
        CREATE TRIGGER IF NOT EXISTS profiles_net_mode_insert AFTER INSERT ON profiles
        WHEN NEW.proxy_id IS NOT NULL AND NEW.net_mode<>'proxy'
        BEGIN UPDATE profiles SET net_mode='proxy' WHERE id = NEW.id; END;
        CREATE TRIGGER IF NOT EXISTS profiles_net_mode_update AFTER UPDATE OF proxy_id ON profiles
        WHEN NEW.proxy_id IS NOT NULL AND NEW.net_mode<>'proxy'
        BEGIN UPDATE profiles SET net_mode='proxy' WHERE id = NEW.id; END;
        CREATE TABLE IF NOT EXISTS warm_queue(
            profile_id TEXT PRIMARY KEY, state TEXT NOT NULL DEFAULT 'wait', queued_at REAL NOT NULL,
            attempts INTEGER NOT NULL DEFAULT 0, next_attempt_at REAL, last_error TEXT NOT NULL DEFAULT '',
            updated_at REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS warm_queue_state ON warm_queue(state, queued_at);
        CREATE TRIGGER IF NOT EXISTS warm_queue_purge AFTER DELETE ON profiles
        BEGIN DELETE FROM warm_queue WHERE profile_id = OLD.id; END;
        CREATE TABLE IF NOT EXISTS auto_actions(
            id INTEGER PRIMARY KEY AUTOINCREMENT, profile_id TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL,
            params_json TEXT NOT NULL DEFAULT '{}', undo_json TEXT NOT NULL DEFAULT '{}',
            created_at REAL NOT NULL, undone_at REAL);
        CREATE INDEX IF NOT EXISTS auto_actions_profile ON auto_actions(profile_id, kind, id);
        CREATE TRIGGER IF NOT EXISTS auto_actions_purge AFTER DELETE ON profiles
        BEGIN DELETE FROM auto_actions WHERE profile_id = OLD.id; END;
        INSERT OR IGNORE INTO settings(key, value)
            SELECT 'personalProfile', id FROM profiles
            WHERE state<>'pendingDeletion' AND (name IN ('Личный', 'Personal') OR proxy_id IS NULL)
            ORDER BY (name IN ('Личный', 'Personal')) DESC, created_at, id LIMIT 1;
        """,
        // v5 — «аккаунт в профиле» (А2): у записи «Паролей» появились почта, телефон, заметка и две отметки —
        // «есть ключ кодов входа» и «есть запасные коды». Новые столбцы добавляет `columns[5]` — до этого текста.
        // Сами ключ кодов и запасные коды в базу не пишутся никогда: они лежат в Связке ключей рядом с паролем
        // (`PasswordStore.codeKey`, `PasswordStore.backupKey`). Старые записи получают пустые поля и отметки «нет».
        // Данные текст не меняет: повторный проход по уже перенесённой базе ничего не сбрасывает.
        """
        SELECT 1;
        """,
        // v6. Версия 1.0 сохраняет существующий вход через INSERT OR REPLACE
        // без полей аккаунта. Для той же записи достаточно обновить время.
        // Обычные UPDATE, удаление записи и создание новой этим не затрагиваются.
        """
        CREATE TRIGGER IF NOT EXISTS logins_keep_account_on_legacy_save
        BEFORE INSERT ON logins
        WHEN NEW.email='' AND NEW.phone='' AND NEW.note='' AND NEW.has_code=0 AND NEW.has_backup=0
          AND EXISTS (
              SELECT 1 FROM logins WHERE id=NEW.id AND profile_id=NEW.profile_id
                AND host=NEW.host AND username=NEW.username
                AND (email<>'' OR phone<>'' OR note<>'' OR has_code<>0 OR has_backup<>0)
          )
        BEGIN
            UPDATE logins SET last_used=NEW.last_used WHERE id=NEW.id;
            SELECT RAISE(IGNORE);
        END;
        """,
        // v7 — свои этапы, напоминания, журнал профиля. Этап профиля по-прежнему строка `profiles.status`: её читает
        // и пишет версия 1.0, поэтому старая сборка новую базу не портит. Здесь — список этапов: у готовых стоит `key`
        // и пустое имя (название на языке интерфейса), прежние имена лежат в `aliases` по одному в строке.
        // Свои статусы, которые уже встречаются у профилей, становятся этапами при чтении (`ProfileStore.adoptStages`):
        // SQLite не умеет сравнивать русские буквы без учёта регистра.
        // `profiles.stage_auto` (columns[7]) = 1 — этап «Прогрев» поставил сам Kaban. Версия 1.0 про отметку не знает: сменила
        // этап — отметка без этапа «Прогрев» снимается при чтении (`ProfileStore.dropStrayAuto`). Триггера нет нарочно:
        // он срабатывал бы на каждую строку массовой смены этапа.
        """
        CREATE TABLE IF NOT EXISTS profile_stages(
            id TEXT PRIMARY KEY, key TEXT NOT NULL DEFAULT '', name TEXT NOT NULL DEFAULT '', aliases TEXT NOT NULL DEFAULT '',
            color TEXT NOT NULL DEFAULT 'gray', sort_order INTEGER NOT NULL DEFAULT 0);
        INSERT INTO profile_stages(id, key, color, sort_order)
            SELECT * FROM (
                SELECT '5A6E0000-0000-4000-8000-000000000001', 'new', 'blue', 1
                UNION ALL SELECT '5A6E0000-0000-4000-8000-000000000002', 'warming', 'orange', 2
                UNION ALL SELECT '5A6E0000-0000-4000-8000-000000000003', 'working', 'green', 3
                UNION ALL SELECT '5A6E0000-0000-4000-8000-000000000004', 'banned', 'red', 4
                UNION ALL SELECT '5A6E0000-0000-4000-8000-000000000005', 'paused', 'gray', 5)
            WHERE NOT EXISTS (SELECT 1 FROM profile_stages);
        CREATE TABLE IF NOT EXISTS profile_reminders(
            id TEXT PRIMARY KEY, profile_id TEXT NOT NULL, due_at REAL NOT NULL, text TEXT NOT NULL DEFAULT '',
            repeats TEXT NOT NULL DEFAULT '', notified_at REAL, created_at REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS profile_reminders_due ON profile_reminders(due_at);
        CREATE TRIGGER IF NOT EXISTS profile_reminders_purge AFTER DELETE ON profiles
        BEGIN DELETE FROM profile_reminders WHERE profile_id = OLD.id; END;
        CREATE TABLE IF NOT EXISTS profile_events(
            id INTEGER PRIMARY KEY AUTOINCREMENT, profile_id TEXT NOT NULL, kind TEXT NOT NULL,
            detail TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS profile_events_profile ON profile_events(profile_id, id);
        CREATE TRIGGER IF NOT EXISTS profile_events_purge AFTER DELETE ON profiles
        BEGIN DELETE FROM profile_events WHERE profile_id = OLD.id; END;
        """,
    ]

    /// Новые столбцы старых таблиц по номеру версии: (таблица, столбец, объявление). Добавляются перед текстом миграции
    /// и только если столбца ещё нет — `ALTER TABLE … ADD COLUMN` сам повтора не переносит.
    static let columns: [Int: [(table: String, column: String, declaration: String)]] = [
        4: [
            ("profiles", "net_mode", "TEXT NOT NULL DEFAULT 'direct'"),
            ("profiles", "auto_off", "INTEGER NOT NULL DEFAULT 0"),
            ("windows", "held", "INTEGER NOT NULL DEFAULT 0"),
        ],
        5: [
            ("logins", "email", "TEXT NOT NULL DEFAULT ''"),
            ("logins", "phone", "TEXT NOT NULL DEFAULT ''"),
            ("logins", "note", "TEXT NOT NULL DEFAULT ''"),
            ("logins", "has_code", "INTEGER NOT NULL DEFAULT 0"),
            ("logins", "has_backup", "INTEGER NOT NULL DEFAULT 0"),
        ],
        7: [("profiles", "stage_auto", "INTEGER NOT NULL DEFAULT 0")],
    ]

    static func addColumns(_ db: SQLiteDatabase, version: Int) throws {
        for c in columns[version] ?? [] {
            let have = Set(try db.query("PRAGMA table_info(\(c.table))").map { $0.string("name") })
            if !have.contains(c.column) { try db.execute("ALTER TABLE \(c.table) ADD COLUMN \(c.column) \(c.declaration)") }
        }
    }

    /// `limit` — остановиться на этой версии (спасение данных повреждённой базы прежней версии).
    static func migrate(_ db: SQLiteDatabase, upTo limit: Int = migrations.count) throws {
        // Ошибку чтения версии не глотаем: «версия 0» запустила бы все миграции заново.
        var version = Int(try db.scalar("PRAGMA user_version").int ?? 0)
        // Отрицательный номер версии (испорченный заголовок файла) — не место в списке миграций (01-Н31): обращение
        // по нему роняло бы программу при каждом запуске. Это ошибка базы: дальше её разбирает спасение.
        guard version >= 0 else { throw SQLError(message: "user_version", code: 11) }
        while version < min(limit, migrations.count) {
            let sql = migrations[version]
            let next = version + 1
            // Номер версии — в той же транзакции: либо миграция и номер вместе, либо ничего.
            try db.transaction {
                try addColumns(db, version: next)
                try db.execute(sql)
                try db.execute("PRAGMA user_version=\(next)")
            }
            version = next
        }
    }
}
