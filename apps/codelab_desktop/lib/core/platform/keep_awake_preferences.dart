import 'package:shared_preferences/shared_preferences.dart';

/// Ключ `shared_preferences`: держать ли компьютер бодрым, пока в сессии идёт
/// ход (`bool`; для включённого значения ключа нет).
const kKeepAwakeKey = 'codelab.keep_awake.during_turn';

/// Порт хранения настройки «Keep the computer awake while a session is
/// working» (change `add-session-management-actions`, D6; spec app-settings
/// «Запрет сна во время активной сессии на странице General»).
///
/// Почему отдельный порт: настройка принадлежит окну app, а не агенту и не
/// профилю (образец — `StartupPreferences`); по умолчанию включена, поэтому в
/// включённом состоянии ключ удаляется.
///
/// Как использовать: [load] НЕ бросает — сбой хранилища и небулево значение
/// дают «включено» (повреждённый файл настроек не должен мешать работе);
/// нечитаемое значение НЕ перезаписывается (данные пользователя не портятся
/// молча, AGENTS.md §2). [save] ошибок не скрывает: их показывает страница с
/// «Retry».
abstract interface class KeepAwakePreferences {
  Future<bool> load();

  Future<void> save(bool enabled);
}

/// [KeepAwakePreferences] в `shared_preferences` под ключом [kKeepAwakeKey].
final class SharedPreferencesKeepAwakePreferences
    implements KeepAwakePreferences {
  /// [open] — шов тестов: по умолчанию `SharedPreferences.getInstance`.
  const SharedPreferencesKeepAwakePreferences({
    Future<SharedPreferences> Function() open = SharedPreferences.getInstance,
  }) : _open = open;

  final Future<SharedPreferences> Function() _open;

  @override
  Future<bool> load() async {
    try {
      final prefs = await _open();
      // `get`, а не `getBool`: небулево значение не должно бросать
      // `TypeError`.
      return switch (prefs.get(kKeepAwakeKey)) {
        final bool enabled => enabled,
        _ => true,
      };
    } on Object {
      return true;
    }
  }

  @override
  Future<void> save(bool enabled) async {
    final prefs = await _open();
    if (enabled) {
      await prefs.remove(kKeepAwakeKey);
    } else {
      await prefs.setBool(kKeepAwakeKey, false);
    }
  }
}
