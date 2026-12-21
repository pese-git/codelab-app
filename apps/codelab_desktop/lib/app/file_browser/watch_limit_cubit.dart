import 'dart:async';

import 'package:cherrypick/cherrypick.dart' show Disposable;
import 'package:codelab_client_acp/codelab_client_acp.dart' show Logger;
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../core/platform/file_browser_preferences.dart';
import '../../core/platform/watch_limit.dart';

/// Единственный владелец лимита наблюдаемых папок панели Files.
///
/// Почему отдельный владелец: лимит читают две точки — строка
/// `settings-general-watch-limit` страницы «General» и `ProjectFilesCubit`;
/// вторая копия значения разошлась бы с первой (spec app-settings «Лимит
/// наблюдения файлового браузера на странице «General»»; design.md change
/// `add-file-tree-ignore-watch-follow`, D6; образец — `AppLanguageCubit`).
///
/// Для чего: состояние — действующий лимит, уже приведённый к диапазону
/// [1, 1024] (`normalizeWatchLimit`). [select] применяет значение сразу и
/// затем пишет его: страница и панель видят смену без перезапуска. Сбой записи
/// не откатывает значение до перезапуска окна и пишется в журнал только
/// типом ошибки (AGENTS.md §16).
///
/// Как использовать: singleton root scope (`CodeLabFileBrowserModule`); в
/// конструкторе читает сохранённое значение (порт не бросает), выбор
/// пользователя до окончания чтения побеждает. `ProjectFilesCubit` получает
/// `stream`, страница — `select`. Закрывается вместе со scope (`Disposable`).
final class WatchLimitCubit extends Cubit<int> implements Disposable {
  WatchLimitCubit({required FileBrowserPreferences preferences, Logger? logger})
    : _preferences = preferences,
      _logger = logger,
      super(kDefaultWatchLimit) {
    unawaited(_load());
  }

  final FileBrowserPreferences _preferences;
  final Logger? _logger;

  /// Номер последнего выбора: чтение, начатое раньше выбора, значение не
  /// перекрывает.
  var _latest = 0;

  Future<void> _load() async {
    final attempt = _latest;
    final value = await _preferences.loadWatchLimit();
    if (isClosed || attempt != _latest) return;
    emit(normalizeWatchLimit(value));
  }

  /// Применяет [raw] (приведённый к диапазону) и записывает его.
  Future<void> select(int raw) async {
    if (isClosed) return;
    final attempt = ++_latest;
    final value = normalizeWatchLimit(raw);
    emit(value);
    try {
      await _preferences.setWatchLimit(value);
    } on Object catch (error) {
      // Только тип: текст исключения может нести путь.
      if (attempt == _latest) {
        _logger?.warning(
          'settings.watch_limit_save_failed',
          context: {'error_type': error.runtimeType.toString()},
        );
      }
    }
  }

  @override
  Future<void> dispose() => close();
}
