import 'dart:async';

import 'package:collection/collection.dart' show DeepCollectionEquality;

import '../cancel/cancel_token.dart';
import '../config/config_issue.dart';
import '../config/config_load_result.dart';
import '../config/core_config.dart';
import '../config/folder_session_config.dart';
import '../config/key_path.dart' show pathComponents, samePath;
import '../config/project_config.dart';
import '../env/execution_env.dart';
import '../host/services.dart';
import '../loop/turn_ids.dart';
import '../util/logger.dart';
import '../util/result.dart';
import 'config_reloader.dart';

/// Конфигурация, с которой открывается сессия (design.md change
/// `require-project-folder`, D21).
///
/// [settings] — `CoreConfig` сессии. [applied] — тройка «конфигурация,
/// каталог, функция модели»: для сессии папки с портом это её собственная
/// запись ([isolated]), для остальных — применённый снимок на момент
/// открытия, из которого берутся каталог и выбор модели.
///
/// [canonicalCwd] — раскрытый `cwd`; по нему же сравнивается доверие и
/// читаются файлы проекта. [cwdResolved] — раскрыл ли его `PathResolver`: без
/// этого доверия проекту нет.
final class SessionScope {
  const SessionScope({
    required this.settings,
    required this.applied,
    required this.canonicalCwd,
    required this.cwdResolved,
    this.isolated = false,
  });

  final CoreConfig settings;
  final AppliedConfig applied;
  final String canonicalCwd;
  final bool cwdResolved;
  final bool isolated;
}

/// Выбирает конфигурацию открываемой сессии по её рабочей папке (design.md
/// changes `add-agent-configuration`, D9; `require-project-folder`, D21).
///
/// Почему отдельно от рантайма: выбор снимка, загрузка конфигурации чужой
/// папки и отказ по ней — одна граница безопасности (сессия не должна
/// получить права и MCP-серверы другого проекта), и читать её нужно целиком.
///
/// Для чего: раскрывает `cwd` и возвращает [SessionScope]. Журналов, сессий и
/// MCP не касается: при отказе ничего ещё не создано.
///
/// Как использовать: `AgentRuntimeImpl` создаёт один экземпляр на свою жизнь
/// (события `config.session.*` пишутся один раз на папку) и вызывает
/// [resolve] до создания журнала. Негодная конфигурация папки —
/// [ProjectConfigException], остановка рантайма — [CancelledException].
final class SessionConfigResolver {
  SessionConfigResolver({
    required AgentCoreServices services,
    required ConfiguredModels Function(CoreConfig config)? modelsFor,
    required CancelToken shutdown,
    required bool Function() isDisposed,
  }) : _services = services,
       _modelsFor = modelsFor,
       _shutdown = shutdown,
       _isDisposed = isDisposed;

  final AgentCoreServices _services;
  final ConfiguredModels Function(CoreConfig config)? _modelsFor;

  /// Прерывает ожидание загрузки при остановке рантайма.
  final CancelToken _shutdown;

  /// Начался ли `dispose()` рантайма. Отдельно от [_shutdown]: токен
  /// отменяется позже, после остановки перезагрузки конфигурации, а загрузка,
  /// завершившаяся в этом промежутке, уже не должна открыть сессию.
  final bool Function() _isDisposed;

  /// Корни, для которых `config.session.outside_root` уже записан: одна
  /// запись на `cwd` за жизнь рантайма (D9).
  final _outsideRootLogged = <String>{};

  /// Папки, для которых `config.session.project` уже записан: одна запись на
  /// папку за жизнь рантайма, как у [_outsideRootLogged] (D21). Событие
  /// `config.session.restart_pending` этим набором не ограничено: оно пишется
  /// на каждое открытие с подстановкой, потому что называет действие
  /// пользователя (design.md change `defer-restart-keys-in-folder-sessions`,
  /// D6).
  final _projectLogged = <String>{};

  /// Папки, для которых `config.session.process_keys_ignored` уже записан.
  /// Ключи берутся по паре снимков загрузки папки (D8): глобальная правка
  /// после старта папке не приписывается.
  final _processKeysLogged = <String>{};

  /// Конфигурация сессии: снимок корня, снимок без проекта или конфигурация
  /// её папки (design.md change `add-agent-configuration`, D9;
  /// `require-project-folder`, D21; agent-runtime «Конфигурация сессии вне
  /// корня запуска»).
  ///
  /// Почему: проектные слои 3–4 прочитаны для корня запуска хоста. Сессия в
  /// другом каталоге (`session/new` с иным `cwd`, подкаталог со своим
  /// `.codelab/`) не должна получать MCP-серверы и правила `allow` чужого
  /// проекта (приоритет 1 — безопасность). Без порта [ProjectConfigLoader]
  /// она берёт снимок без проектных слоёв; с портом — полный `CoreConfig`
  /// своей папки, каталог и функцию модели (тройка сессии), которые держит до
  /// закрытия. Ключи сборки (capability, профиль) остаются общими: они уже
  /// вошли в сервисы и профиль хоста.
  ///
  /// `cwd` перед сравнением канонизируется ([_canonicalCwd]): корень проекта в
  /// конфигурации уже канонический, и сессия, открытая по symlink на проект,
  /// иначе получила бы снимок без проекта и потеряла бы его `permissions.deny`
  /// (приоритет 1).
  Future<SessionScope> resolve(
    AppliedConfig start, {
    required SessionId id,
    required String cwd,
    required Logger logger,
  }) async {
    final (path: canonical, resolved: canonicalResolved) = await _canonicalCwd(
      cwd,
    );
    final config = start.config;
    final port = _services.projectConfig;
    final root = config.projectRoot;
    if (port != null && root != null && !samePath(canonical, root)) {
      return _projectScope(
        start,
        port,
        id,
        cwd,
        canonical,
        canonicalResolved,
        logger,
      );
    }
    final settings = config.forSessionCwd(canonical);
    if (!identical(settings, config) &&
        _outsideRootLogged.add(pathComponents(cwd).join('/'))) {
      logger.log(
        LogLevel.info,
        'config.session.outside_root',
        fields: {
          'session_id': id.value,
          'cwd': cwd,
          'config_root': config.projectRoot,
        },
      );
    }
    return SessionScope(
      settings: settings,
      applied: start,
      canonicalCwd: canonical,
      cwdResolved: canonicalResolved,
    );
  }

  /// Тройка сессии папки, отличной от корня запуска (D21): `loadForProject`,
  /// подстановка отложенного, `validateSnapshot`, `modelsFor` — по порядку,
  /// без кэша.
  ///
  /// Подстановка ([deferForFolderSession], design.md change
  /// `defer-restart-keys-in-folder-sessions`, D2–D5): то, что перезагрузка
  /// корня отложила бы до перезапуска (R0-1, R0-4), сессия папки получает из
  /// применённого снимка [start], а не из свежепрочитанных файлов. Иначе
  /// сессия другой папки обходила бы правило «только после перезапуска».
  /// База — [start], захваченный до `await loadForProject`: перезагрузка
  /// корня, завершившаяся во время загрузки, базу не меняет (D9).
  ///
  /// Любая проблема — [ProjectConfigException] (fail closed): ни снимок корня,
  /// ни снимок без проекта не подставляются, потому что сессия без запретов
  /// своего проекта слабее, чем ждёт пользователь (приоритет 1). Остановка
  /// рантайма прерывает ожидание загрузки: сессия не создаётся, MCP не
  /// стартует.
  Future<SessionScope> _projectScope(
    AppliedConfig start,
    ProjectConfigLoader port,
    SessionId id,
    String cwd,
    String canonical,
    bool canonicalResolved,
    Logger logger,
  ) async {
    final ConfigLoadResult result;
    try {
      final load = port.loadForProject(canonical);
      // Порядок завершений задаёт хост: остановка не ждёт зависшую загрузку.
      final raced = await Future.any<ConfigLoadResult?>([
        load,
        _shutdown.onCancel.then((_) => null),
      ]);
      if (raced == null) {
        // Загрузка, завершившаяся после остановки, не теряется молча (§12):
        // класс ошибки — в `debug`, без текста (в нём могут быть пути).
        unawaited(
          load.then<void>(
            (_) {},
            onError: (Object error) {
              logger.log(
                LogLevel.debug,
                'config.session.project_load_after_shutdown',
                fields: {'error_class': error.runtimeType.toString()},
              );
            },
          ),
        );
        throw const CancelledException(ShutdownCancel());
      }
      result = raced;
    } on CancelledException {
      rethrow;
    } on Object catch (error) {
      // Текст исключения мог бы нести пути или значения: наружу — только класс.
      throw _refuseProject(canonical, logger, [
        ConfigIssue(
          kind: ConfigIssueKind.semantic,
          key: '',
          source: 'project config',
          message:
              'the project config could not be loaded (${error.runtimeType})',
        ),
      ]);
    }
    if (_isDisposed()) {
      throw const CancelledException(ShutdownCancel());
    }
    if (result.config == null || result.issues.isNotEmpty) {
      throw _refuseProject(
        canonical,
        logger,
        result.issues.isNotEmpty
            ? result.issues
            : [
                ConfigIssue(
                  kind: ConfigIssueKind.semantic,
                  key: '',
                  source: 'project config',
                  message: 'the config source returned no config',
                ),
              ],
      );
    }
    // Без `ConfigSource` у рантайма нет `values` применённого снимка (они
    // приходят из `initial` источника), а значит, нет и сравнения: пустая
    // карта дала бы ложный отказ по правам и ложный `restart_pending`. Такой
    // хост перезагрузки не имеет, и подставлять нечего. Реальные хосты
    // реализуют оба порта одним классом (`FileConfigSource`).
    final deferred = _services.config == null
        ? FolderSessionAccepted(result.config!)
        : deferForFolderSession(
            applied: start.config,
            appliedValues: start.values,
            folder: result,
          );
    final FolderSessionAccepted(:config, :restartKeys) = switch (deferred) {
      final FolderSessionAccepted accepted => accepted,
      FolderSessionRefused(:final problem) => throw _refuseProject(
        canonical,
        logger,
        [problem],
      ),
    };
    final recheck = config.validateSnapshot();
    if (recheck.isNotEmpty) {
      throw _refuseProject(canonical, logger, recheck);
    }
    final build = _modelsFor;
    if (build == null) {
      throw StateError(
        'the runtime has a ProjectConfigLoader but no modelsFor',
      );
    }
    final ConfiguredModels models;
    try {
      models = build(config);
    } on Object catch (error) {
      throw _refuseProject(canonical, logger, [
        ConfigIssue(
          kind: ConfigIssueKind.semantic,
          key: '',
          source: 'project config',
          message:
              'the model catalog could not be built (${error.runtimeType})',
        ),
      ]);
    }
    final folder = pathComponents(canonical).join('/');
    if (_projectLogged.add(folder)) {
      logger.log(
        LogLevel.info,
        'config.session.project',
        fields: {
          'session_id': id.value,
          'cwd': cwd,
          // Корень процесса, а не источник конфигурации: конфигурация сессии
          // читается из слоёв её `cwd` (D6; прежнее имя `config_root`
          // выдавало корень за источник).
          'process_root': start.config.projectRoot,
          'trusted':
              canonicalResolved &&
              config.trustedProjects.any((r) => samePath(r, canonical)),
        },
      );
    }
    if (restartKeys.isNotEmpty) {
      // Без значений и без `_projectLogged`: это действие пользователя
      // («Restart agent»), `session_id` связывает его с сессией (D6, §16).
      logger.log(
        LogLevel.warning,
        'config.session.restart_pending',
        fields: {'session_id': id.value, 'cwd': cwd, 'keys': restartKeys},
      );
    }
    // Ключи процесса из слоёв папки не применяются (таблица D21): к папке
    // приписываются только ключи, которые задают её проектные слои (D8).
    final ignored = _ignoredProcessKeys(result);
    if (ignored.isNotEmpty && _processKeysLogged.add(folder)) {
      logger.log(
        LogLevel.warning,
        'config.session.process_keys_ignored',
        fields: {'session_id': id.value, 'keys': ignored},
      );
    }
    return SessionScope(
      settings: config,
      canonicalCwd: canonical,
      cwdResolved: canonicalResolved,
      applied: AppliedConfig(
        config: config,
        stream: models.stream,
        catalog: models.catalog,
        values: result.values,
        host: start.host,
        loadedAt: _services.clock.now(),
        sources: result.sources,
      ),
      isolated: true,
    );
  }

  /// Ключи процесса (`HostSettings`, `exec.*`, `compaction.enabled`,
  /// `trusted_projects`), которые задают проектные слои папки: значение в
  /// `values` загрузки отличается от `withoutProjectValues` той же загрузки
  /// (design.md change `defer-restart-keys-in-folder-sessions`, D8). Только
  /// имена, без значений (§16).
  ///
  /// Почему не сравнение с применённым снимком (прежнее D21): глобальная
  /// правка файла после старта давала ложное предупреждение, хотя папка ключ
  /// не задавала. Без проектных слоёв (`withoutProject == null`) ключей нет.
  static List<String> _ignoredProcessKeys(ConfigLoadResult load) {
    final bare = load.config?.withoutProject;
    if (bare == null) {
      return const [];
    }
    final applied = load.config?.withoutProjectValues ?? const {};
    final folder = load.values;
    const sections = [
      'secrets',
      'sessions',
      'logging',
      'config',
      'profile',
      'exec',
      'trusted_projects',
      'compaction.enabled',
    ];
    bool isProcessKey(String key) => sections.any(
      (s) => key == s || key.startsWith('$s.') || key.startsWith('$s['),
    );
    const equality = DeepCollectionEquality();
    return [
      for (final entry in folder.entries)
        if (isProcessKey(entry.key) &&
            !equality.equals(applied[entry.key], entry.value))
          entry.key,
    ]..sort();
  }

  /// Отказ по конфигурации папки: лог `config.session.project_invalid` (только
  /// источник, позиция, ключ и класс проблемы, без текстов и значений, §16) и
  /// исключение для вызывающего.
  ProjectConfigException _refuseProject(
    String canonical,
    Logger logger,
    List<ConfigIssue> issues,
  ) {
    logger.log(
      LogLevel.error,
      'config.session.project_invalid',
      fields: {
        'cwd': canonical,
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
    return ProjectConfigException(
      cwd: canonical,
      issues: List.unmodifiable(issues),
    );
  }

  /// Канонический `cwd` сессии: `realpath` необязательного `PathResolver`
  /// базового окружения (design.md change `add-agent-configuration`, D9;
  /// `add-agent-project-files`, D4).
  ///
  /// Один результат служит и выбору снимка конфигурации, и сравнению с
  /// `trustedProjects`, и запросу порту файлов проекта: сессия по symlink на
  /// доверенный корень не должна терять доверие, а symlink на чужой каталог —
  /// получать его (приоритет 1). IO остаётся в порте: ядро путь сам не
  /// раскрывает. Путь не раскрылся (нет файла, нет `PathResolver`) —
  /// `resolved: false`: для снимка конфигурации путь берётся как есть, но
  /// доверия проекту он не даёт (fail closed): лексическое `..` или symlink,
  /// не раскрытые резолвером, не должны совпасть с доверенным корнем.
  Future<({String path, bool resolved})> _canonicalCwd(String cwd) async {
    if (_services.baseEnv case final PathResolver resolver) {
      if (await resolver.realpath(cwd) case Ok(:final value)) {
        return (path: value, resolved: true);
      }
    }
    return (path: cwd, resolved: false);
  }
}
