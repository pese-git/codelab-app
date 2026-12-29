import 'dart:async';

import 'package:codelab_client_acp/codelab_client_acp.dart' show Logger;
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/platform/keep_awake_preferences.dart';
import '../../../core/platform/startup_preferences.dart';
import '../../workbench/application/keep_awake_controller.dart';

/// Состояние строки «Reopen the last project and its tabs».
///
/// Для чего: чистые значения для переключателя. [saveFailed] — запись не
/// удалась: переключатель остаётся в выбранном положении, страница показывает
/// предупреждение с «Retry» (spec app-settings «Открытие последнего проекта
/// при запуске»).
final class StartupSettingsState {
  const StartupSettingsState({
    this.reopenLastProject = true,
    this.saveFailed = false,
    this.keepAwake = true,
    this.keepAwakeSupported = false,
    this.keepAwakeSaveFailed = false,
  });

  final bool reopenLastProject;
  final bool saveFailed;

  /// Строка «Keep the computer awake while a session is working» (change
  /// `add-session-management-actions`, D6): значение настройки (по умолчанию
  /// включено), поддержка платформой (`false` — строка недоступна с
  /// пояснением) и сбой записи («Retry»).
  final bool keepAwake;
  final bool keepAwakeSupported;
  final bool keepAwakeSaveFailed;

  StartupSettingsState copyWith({
    bool? reopenLastProject,
    bool? saveFailed,
    bool? keepAwake,
    bool? keepAwakeSupported,
    bool? keepAwakeSaveFailed,
  }) => StartupSettingsState(
    reopenLastProject: reopenLastProject ?? this.reopenLastProject,
    saveFailed: saveFailed ?? this.saveFailed,
    keepAwake: keepAwake ?? this.keepAwake,
    keepAwakeSupported: keepAwakeSupported ?? this.keepAwakeSupported,
    keepAwakeSaveFailed: keepAwakeSaveFailed ?? this.keepAwakeSaveFailed,
  );
}

/// Владелец значения «открывать последний проект» на странице «General»
/// (design.md change `add-app-general-page`, D9).
///
/// Почему отдельный Cubit: значение читается приложением только при старте
/// (`SettingsCubit`), живой подписки на него нет, а строке страницы нужны
/// загрузка, запись и состояние сбоя. Рабочего пространства и подключения у
/// Cubit нет, поэтому переключение не может тронуть открытый проект, сессии и
/// агента.
///
/// Как использовать: composition root создаёт Cubit на каждое открытие
/// страницы (`CodeLabDependencies.createStartupSettingsCubit`), страница зовёт
/// [load] и закрывает его вместе с собой. [select] записывает выбор сразу;
/// при сбое значение остаётся выбранным, а [retry] повторяет запись. Журнал —
/// только имя типа ошибки, без текста и путей (CFG-10; AGENTS.md §16).
///
/// Строка запрета сна (change `add-session-management-actions`, D6) живёт в
/// том же блоке «Startup and files» и в том же Cubit: значение читает порт
/// [KeepAwakePreferences], применяет к локу `KeepAwakeController`
/// ([selectKeepAwake] — немедленно, до записи), сбой записи оставляет
/// выбранное положение и показывает «Retry» ([retryKeepAwake]). Без
/// [keepAwake] (тесты страницы без запрета сна) строка недоступна.
class StartupSettingsCubit extends Cubit<StartupSettingsState> {
  StartupSettingsCubit({
    required StartupPreferences preferences,
    KeepAwakeController? keepAwake,
    KeepAwakePreferences? keepAwakePreferences,
    Logger? logger,
  }) : _preferences = preferences,
       _keepAwake = keepAwake,
       _keepAwakePreferences = keepAwakePreferences,
       _logger = logger,
       super(
         StartupSettingsState(
           keepAwakeSupported: keepAwake?.isSupported ?? false,
         ),
       );

  final StartupPreferences _preferences;
  final KeepAwakeController? _keepAwake;
  final KeepAwakePreferences? _keepAwakePreferences;
  final Logger? _logger;

  /// Номер последнего выбора пользователя: итог более ранней записи или
  /// чтения не должен менять состояние после более позднего выбора.
  var _latest = 0;

  /// Читает сохранённое значение; нечитаемое — «включено» (порт не бросает).
  Future<void> load() async {
    final attempt = _latest;
    final attemptKeepAwake = _latestKeepAwake;
    final load = await _preferences.load();
    final keepAwake = await _keepAwakePreferences?.load();
    if (isClosed) {
      return;
    }
    emit(
      state.copyWith(
        reopenLastProject: attempt == _latest
            ? load.reopenLastProject
            : state.reopenLastProject,
        keepAwake: keepAwake != null && attemptKeepAwake == _latestKeepAwake
            ? keepAwake
            : state.keepAwake,
      ),
    );
  }

  /// Выбор пользователя: записывает [value] сразу.
  Future<void> select(bool value) async {
    final attempt = ++_latest;
    if (!isClosed) {
      emit(state.copyWith(reopenLastProject: value, saveFailed: false));
    }
    try {
      await _preferences.save(value);
    } on Object catch (error) {
      _logger?.warning(
        'settings.reopen_last_project_save_failed',
        context: {'error_type': error.runtimeType.toString()},
      );
      if (!isClosed && attempt == _latest) {
        emit(state.copyWith(reopenLastProject: value, saveFailed: true));
      }
      return;
    }
    _logger?.info(
      'settings.reopen_last_project_changed',
      context: {'enabled': value},
    );
  }

  /// Повторяет запись выбранного значения после сбоя; без сбоя — пусто.
  Future<void> retry() async {
    if (state.saveFailed) {
      await select(state.reopenLastProject);
    }
  }

  /// Номер последнего выбора в строке запрета сна (как [_latest]).
  var _latestKeepAwake = 0;

  /// Выбор пользователя в строке запрета сна: применяется к контроллеру сразу
  /// (выключение немедленно освобождает лок), затем записывается. Платформа
  /// без поддержки — выбор игнорируется (строка недоступна).
  Future<void> selectKeepAwake(bool value) async {
    final keepAwake = _keepAwake;
    final preferences = _keepAwakePreferences;
    if (keepAwake == null || preferences == null || !keepAwake.isSupported) {
      return;
    }
    final attempt = ++_latestKeepAwake;
    if (!isClosed) {
      emit(state.copyWith(keepAwake: value, keepAwakeSaveFailed: false));
    }
    await keepAwake.setEnabled(value);
    try {
      await preferences.save(value);
    } on Object catch (error) {
      _logger?.warning(
        'settings.keep_awake_save_failed',
        context: {'error_type': error.runtimeType.toString()},
      );
      if (!isClosed && attempt == _latestKeepAwake) {
        emit(state.copyWith(keepAwake: value, keepAwakeSaveFailed: true));
      }
      return;
    }
    _logger?.info('settings.keep_awake_changed', context: {'enabled': value});
  }

  /// Повторяет запись после сбоя; без сбоя — пусто.
  Future<void> retryKeepAwake() async {
    if (state.keepAwakeSaveFailed) {
      await selectKeepAwake(state.keepAwake);
    }
  }
}
