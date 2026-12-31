import 'dart:async';

import '../config/config_issue.dart';
import '../config/config_load_result.dart';
import '../config/config_reload_plan.dart';
import '../config/config_source.dart';
import '../config/core_config.dart';
import '../config/host_settings.dart';
import '../host/services.dart';
import '../llm/model_catalog.dart';
import '../llm/stream_function.dart';
import '../util/logger.dart';
import 'config_reload.dart';

/// Применённый снимок рантайма: заменяется одним присваиванием (design.md
/// change `add-config-writer-and-reload`, D8).
///
/// Почему запись, а не отдельные поля: шаг, ход и проверка разрешения читают
/// полный `CoreConfig`, функцию модели и каталог вместе и не должны видеть
/// смесь двух снимков. [values] и [host] — основа следующего сравнения;
/// [host] не меняется до перезапуска (ключи хоста `restartRequired`).
final class AppliedConfig {
  const AppliedConfig({
    required this.config,
    required this.stream,
    required this.catalog,
    required this.values,
    required this.host,
    required this.loadedAt,
    required this.sources,
  });

  final CoreConfig config;
  final StreamFunction stream;
  final ModelCatalog catalog;
  final Map<String, Object?> values;
  final HostSettings? host;
  final DateTime loadedAt;
  final List<String> sources;
}

/// Доводит новый снимок до живых сессий и возвращает начатые этим замены
/// MCP-серверов. [keysChanged] — изменился ли хотя бы один ключ.
///
/// Как использовать: вызывается синхронно и уже после замены снимка
/// (`ConfigReloader.applied` равен [after]). Не должен бросать: исключение дало
/// бы итог `failed` при заменённом снимке. Возвращённые `Future` не должны
/// завершаться ошибкой: она вышла бы из `ConfigReloader.reload`.
typedef ConfigReplaced =
    List<Future<void>> Function(
      AppliedConfig before,
      AppliedConfig after, {
      required bool keysChanged,
    });

/// Перезагружает конфигурацию рантайма и владеет применённым снимком
/// (design.md change `add-config-writer-and-reload`, D8, D14; CFG-15, CFG-16).
///
/// Почему отдельно от рантайма: снимок, идущая перезагрузка, её повтор и
/// последняя неудача меняются только вместе, а остальному рантайму нужен
/// лишь готовый [applied]. Здесь одно место, где снимок заменяется, поэтому
/// правило «между чтением и заменой нет `await`» легко проверить.
///
/// Для чего: отвечает за `reloadConfig`, `checkConfig` и `configStatus`
/// рантайма и за сигналы `ConfigSource.changes`. О сессиях не знает: их
/// обновляет обратный вызов [ConfigReplaced].
///
/// Как использовать: создаёт `AgentRuntimeImpl` один раз; подписка на сигналы
/// начинается сразу и живёт до [dispose]. После [dispose] результат идущей
/// перезагрузки отбрасывается.
final class ConfigReloader {
  ConfigReloader({
    required AgentCoreServices services,
    required ConfiguredModels Function(CoreConfig config)? modelsFor,
    required AppliedConfig initial,
    required ConfigReplaced onReplaced,
  }) : _services = services,
       _modelsFor = modelsFor,
       _applied = initial,
       _onReplaced = onReplaced {
    // Сигнал после `dispose()` не приходит (D8, «Конкурентность и поздние
    // события»).
    _subscription = services.config?.changes.listen(_onConfigSignal);
  }

  final AgentCoreServices _services;
  final ConfiguredModels Function(CoreConfig config)? _modelsFor;
  final ConfigReplaced _onReplaced;

  /// Применённый снимок: заменяется целиком одним присваиванием (D8,
  /// «Двойной снимок невозможен»).
  AppliedConfig get applied => _applied;
  AppliedConfig _applied;

  StreamSubscription<void>? _subscription;
  var _disposed = false;

  /// Идущая перезагрузка и повтор, поставленный во время неё (шаг 1 D8).
  Future<ConfigApplyReport>? _reloading;
  Completer<ConfigApplyReport>? _repeat;

  /// Ключи, ждущие перезапуска, по последней успешной перезагрузке. Сравнение
  /// идёт с применённым снимком, где отложенные листья остаются прежними,
  /// поэтому множество уже накопительное, а вернувшийся в файле ключ из него
  /// пропадает.
  var _pending = const <String>[];
  DateTime? _lastFailureAt;
  var _lastIssues = const <ConfigIssue>[];

  /// Прекращает приём сигналов и отбрасывает идущую перезагрузку и её повтор:
  /// результат после `dispose()` не применяется (D8, шаг 2).
  Future<void> dispose() async {
    _disposed = true;
    final subscription = _subscription;
    _subscription = null;
    if (_repeat case final repeat? when !repeat.isCompleted) {
      repeat.complete(_discarded());
    }
    _repeat = null;
    await subscription?.cancel();
  }

  ConfigSource _requireSource() =>
      _services.config ?? (throw StateError('the runtime has no ConfigSource'));

  /// Итог перезагрузки, результат которой отброшен из-за `dispose()`.
  ConfigApplyReport _discarded() =>
      ConfigApplyReport(outcome: ConfigReloadOutcome.unchanged);

  /// Сигнал `ConfigSource.changes`: ошибка перезагрузки не должна уйти в зону
  /// хоста (AGENTS.md §12). [reload] не бросает, а эта защита в глубину
  /// пишет `config.reload.failed` с `error_class`, если что-то всё же бросило.
  void _onConfigSignal(void _) {
    unawaited(
      reload().then<void>(
        (_) {},
        onError: (Object error, StackTrace stack) {
          _services.logger.log(
            LogLevel.error,
            'config.reload.failed',
            fields: {'error_class': error.runtimeType.toString()},
            error: error.runtimeType,
            stack: stack,
          );
        },
      ),
    );
  }

  /// Перезагружает конфигурацию (`AgentRuntime.reloadConfig`). Сбой загрузки
  /// или проверки — итог `failed`, а не исключение: прежний снимок цел
  /// (CFG-15). Без `ConfigSource` — [StateError].
  Future<ConfigApplyReport> reload() {
    final source = _requireSource();
    if (_disposed) {
      return Future.value(_discarded());
    }
    // Шаг 1 (коалесценция): во время идущей перезагрузки ставится не больше
    // одного повтора, и все такие вызовы получают его итог — он видит
    // последние файлы.
    if (_reloading != null) {
      return (_repeat ??= Completer<ConfigApplyReport>()).future;
    }
    return _startReload(source);
  }

  Future<ConfigApplyReport> _startReload(ConfigSource source) {
    final run = _reloadOnce(source);
    _reloading = run;
    // `run` не завершается ошибкой: исключения превращены в итог `failed`.
    unawaited(
      run.whenComplete(() {
        _reloading = null;
        final repeat = _repeat;
        _repeat = null;
        if (repeat == null || repeat.isCompleted) {
          return;
        }
        repeat.complete(_disposed ? _discarded() : _startReload(source));
      }),
    );
    return run;
  }

  Future<ConfigApplyReport> _reloadOnce(ConfigSource source) async {
    final ConfigLoadResult result;
    try {
      result = await source.load();
    } on Object catch (error, stack) {
      return _failedByException(error, stack);
    }
    // Шаг 2: после `dispose()` результат отбрасывается; дальше до замены
    // снимка нет ни одного `await` (D8, «Двойной снимок невозможен»).
    if (_disposed) {
      return _discarded();
    }
    final ConfigApplyReport report;
    // Замены серверов конфига живых сессий (шаг 7а), начатые этим снимком.
    final applies = <Future<void>>[];
    try {
      report = _applyLoaded(result, applies);
    } on Object catch (error, stack) {
      return _failedByException(error, stack);
    }
    // Шаг 7а: серверы конфига живых сессий (D10). Ожидание — после замены
    // снимка, поэтому «двойного снимка» нет; сбой замены не меняет итог
    // (`SessionMcpUpdates.applyConfig` не бросает).
    if (applies.isNotEmpty) {
      await Future.wait(applies);
    }
    return report;
  }

  ConfigApplyReport _applyLoaded(
    ConfigLoadResult result,
    List<Future<void>> applies,
  ) {
    final loaded = result.config;
    // Шаг 3: невалидный конфиг — прежний снимок цел, клиентам ничего (CFG-15).
    if (loaded == null || result.issues.isNotEmpty) {
      return _failedByIssues(
        result.issues.isNotEmpty
            ? result.issues
            : [
                ConfigIssue(
                  kind: ConfigIssueKind.semantic,
                  key: '',
                  source: 'config reload',
                  message: 'the config source returned no config',
                ),
              ],
        result.sources,
      );
    }
    final previous = _applied;
    // Шаги 4–5: ключи diff, отложенные ключи, прежние значения отложенных.
    final plan = planConfigReload(
      previousValues: previous.values,
      previous: previous.config,
      nextValues: result.values,
      next: loaded,
    );
    // План покрывает оба снимка: полный и без проекта (R0-1); применяется
    // он целиком или не применяется вовсе.
    final merged = CoreConfig.withDeferred(
      previous.config,
      loaded,
      plan.deferred,
      withoutProjectValues: plan.appliedWithoutProjectValues,
    );
    final recheck = merged.validateSnapshot();
    if (recheck.isNotEmpty) {
      return _failedByIssues(recheck, result.sources);
    }
    // Шаг 6: пересборка функции модели и сброс кэша секретов — при каждой
    // успешной загрузке, даже без изменённых ключей: значение в хранилище или
    // переменная могли смениться, а цепочки провайдеров держат ключ. Сброс
    // идёт после сборки: если `modelsFor` бросил, снимок прежний, и кэш его
    // секретов не сбрасывается. Сборка ключ не читает
    // (`createConfiguredStreamFunction` разрешает лениво); если начнёт —
    // сброс нужно вернуть до сборки.
    final build =
        _modelsFor ??
        (throw StateError('the runtime has a ConfigSource but no modelsFor'));
    final models = build(merged);
    _services.secrets?.invalidate();
    // Одна атомарная замена записи: снимок, значения, функция модели и
    // каталог. `HostSettings` не меняются до перезапуска (D8, шаг 5).
    final next = AppliedConfig(
      config: merged,
      stream: models.stream,
      catalog: models.catalog,
      values: plan.appliedValues,
      host: previous.host,
      loadedAt: _services.clock.now(),
      sources: result.sources,
    );
    _applied = next;
    _pending = plan.restartRequiredKeys;
    _lastIssues = const [];
    // Шаг 7: живые сессии получают модель, опции и серверы нового снимка.
    applies.addAll(_onReplaced(previous, next, keysChanged: !plan.isEmpty));
    if (plan.restartRequiredKeys.isNotEmpty) {
      _services.logger.log(
        LogLevel.warning,
        'config.reload.restart_required',
        fields: {'keys': plan.restartRequiredKeys},
      );
    }
    if (plan.isEmpty) {
      _services.logger.log(LogLevel.debug, 'config.reload.noop');
      return ConfigApplyReport(outcome: ConfigReloadOutcome.unchanged);
    }
    _services.logger.log(
      LogLevel.info,
      'config.reload.applied',
      fields: {
        'keys': plan.changedKeys,
        'restart_required': plan.restartRequiredKeys,
      },
    );
    return ConfigApplyReport(
      outcome: ConfigReloadOutcome.applied,
      changedKeys: plan.changedKeys,
      restartRequiredKeys: plan.restartRequiredKeys,
    );
  }

  ConfigApplyReport _failedByIssues(
    List<ConfigIssue> issues,
    List<String> sources,
  ) {
    _lastFailureAt = _services.clock.now();
    _lastIssues = List.unmodifiable(issues);
    // Только источник, позиция, путь и класс проблемы: значения ключей в лог не
    // попадают (CFG-2, D14).
    _services.logger.log(
      LogLevel.error,
      'config.reload.failed',
      fields: {
        'sources': sources,
        'issues': [
          for (final issue in issues)
            {
              'source': issue.source,
              'line': issue.line,
              'column': issue.column,
              'key': issue.key,
              'kind': issue.kind.name,
            },
        ],
      },
    );
    return ConfigApplyReport(
      outcome: ConfigReloadOutcome.failed,
      issues: issues,
    );
  }

  ConfigApplyReport _failedByException(Object error, StackTrace stack) {
    if (_disposed) {
      return _discarded();
    }
    final issue = ConfigIssue(
      kind: ConfigIssueKind.semantic,
      key: '',
      source: 'config reload',
      message: 'the config could not be reloaded (${error.runtimeType})',
    );
    _lastFailureAt = _services.clock.now();
    _lastIssues = [issue];
    // Текст исключения мог бы содержать значение: в лог идёт только класс.
    _services.logger.log(
      LogLevel.error,
      'config.reload.failed',
      fields: {'error_class': error.runtimeType.toString()},
      error: error.runtimeType,
      stack: stack,
    );
    return ConfigApplyReport(
      outcome: ConfigReloadOutcome.failed,
      issues: [issue],
    );
  }

  /// Проверяет файлы, ничего не применяя (`AgentRuntime.checkConfig`).
  Future<ConfigLoadResult> check() async {
    final source = _requireSource();
    // Проверка не сдвигает базу наблюдателя: иначе правка, ждущая debounce,
    // перестала бы давать сигнал и не применилась бы (D7, D8).
    final result = await source.load(rebase: false);
    final config = result.config;
    if (config == null || result.issues.isNotEmpty) {
      return result;
    }
    final plan = planConfigReload(
      previousValues: _applied.values,
      previous: _applied.config,
      nextValues: result.values,
      next: config,
    );
    // То, что отклонила бы перезагрузка (`failed`), `check` не выдаёт за
    // «valid»: тот же пересчёт снимка с отложенными частями и его проверка.
    final recheck = CoreConfig.withDeferred(
      _applied.config,
      config,
      plan.deferred,
    ).validateSnapshot();
    if (recheck.isNotEmpty) {
      return ConfigLoadResult(
        warnings: result.warnings,
        issues: recheck,
        sources: result.sources,
      );
    }
    if (plan.restartRequiredKeys.isEmpty) {
      return result;
    }
    // Отложенные ключи — предупреждения результата: команда `/config check`
    // печатает их строкой `Restart required` (D8, шаг 5).
    return ConfigLoadResult(
      config: result.config,
      host: result.host,
      issues: result.issues,
      warnings: [
        ...result.warnings,
        for (final key in plan.restartRequiredKeys)
          ConfigIssue(
            kind: ConfigIssueKind.semantic,
            key: key,
            source: 'config reload',
            message: 'applies only after a restart',
            event: 'config.reload.restart_required',
            fields: {'key': key},
          ),
      ],
      sources: result.sources,
      values: result.values,
    );
  }

  /// Состояние на момент вызова (`AgentRuntime.configStatus`).
  ConfigStatus status() => ConfigStatus(
    loadedAt: _applied.loadedAt,
    sources: _applied.sources,
    lastFailureAt: _lastFailureAt,
    lastIssues: _lastIssues,
    pendingRestartKeys: _pending,
  );
}
