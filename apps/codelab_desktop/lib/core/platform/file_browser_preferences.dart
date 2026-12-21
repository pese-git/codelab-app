import 'package:shared_preferences/shared_preferences.dart';

import 'watch_limit.dart';

/// Порт хранения настроек файлового браузера (панели Files).
///
/// Почему отдельный порт: настройки принадлежат окну app, а не агенту и не
/// профилю, поэтому `config.yaml` и `profiles.json` не трогаются (образец —
/// `StartupPreferences`, `AppLanguagePreferences`; design.md change
/// `add-file-tree-ignore-watch-follow`, D6). Порт общий для настроек панели:
/// `show_ignored` (итерация 3 того же change) добавляется сюда же, второго
/// порта нет.
///
/// Как использовать: [loadWatchLimit] НЕ бросает: сбой хранилища и
/// недопустимое значение дают [kDefaultWatchLimit]. [setWatchLimit] пишет
/// приведённое значение; ошибки записи порт не скрывает — их обрабатывает
/// владелец (`WatchLimitCubit`).
abstract interface class FileBrowserPreferences {
  Future<int> loadWatchLimit();

  Future<void> setWatchLimit(int value);
}

/// [FileBrowserPreferences] в `shared_preferences` под ключом [kWatchLimitKey].
///
/// Недопустимое сохранённое значение читается как дефолт/клэмп и НЕ
/// перезаписывается: данные пользователя не портятся молча (AGENTS.md §2).
final class SharedPreferencesFileBrowserPreferences
    implements FileBrowserPreferences {
  /// [open] — шов тестов: по умолчанию `SharedPreferences.getInstance`.
  const SharedPreferencesFileBrowserPreferences({
    Future<SharedPreferences> Function() open = SharedPreferences.getInstance,
  }) : _open = open;

  final Future<SharedPreferences> Function() _open;

  @override
  Future<int> loadWatchLimit() async {
    try {
      final prefs = await _open();
      // `get`, а не `getInt`: чужой тип не должен бросать `TypeError`.
      return normalizeWatchLimit(prefs.get(kWatchLimitKey));
    } on Object {
      return kDefaultWatchLimit;
    }
  }

  @override
  Future<void> setWatchLimit(int value) async {
    final prefs = await _open();
    await prefs.setInt(kWatchLimitKey, normalizeWatchLimit(value));
  }
}
