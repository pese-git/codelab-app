import 'dart:async';

import '../agents/agent_definition.dart';
import '../cancel/cancel_token.dart';
import '../commands/command_template.dart';
import '../config/core_config.dart';
import '../config/key_path.dart' show samePath;
import '../host/host_profile.dart';
import '../host/services.dart';
import '../llm/model_catalog.dart';
import '../loop/turn_ids.dart';
import '../permissions/agent_config_paths.dart';
import '../project/project_context.dart';
import '../project/project_extensions.dart';
import '../project/project_files.dart';
import '../skills/catalog_entries.dart';
import '../skills/skill_catalog.dart';
import '../skills/skill_files.dart';
import '../util/logger.dart';

/// Предел каждой фазы чтения при открытии сессии (design.md change
/// `add-agent-project-files`, D6).
const _phaseTimeout = Duration(seconds: 5);

/// Файлы проекта сессии: контекст инструкций, шаблоны команд и определения
/// агентов.
final class SessionProjectFiles {
  const SessionProjectFiles(
    this.context,
    this.templates,
    this.agents, [
    this.subagentAgents = const [],
  ]);

  /// Порта нет, он упал или не уложился в таймаут: сессия без файлов проекта.
  static const none = SessionProjectFiles(null, [], []);

  final ProjectContext? context;
  final List<CommandTemplate> templates;

  /// Определения для опции `agent` сессии (`scope` `session` и `both`).
  final List<AgentDefinition> agents;

  /// Определения для типов субагентов (`scope` `subagent` и `both`).
  final List<AgentDefinition> subagentAgents;
}

/// Навыки сессии: снимок каталога и корни для PERM-11 (design.md change
/// `add-agent-skills`, D17).
final class SessionSkills {
  const SessionSkills(this.catalog, this.sessionRoots);

  /// Фаза не дала результата (нет порта, `skills.enabled: false`, таймаут,
  /// исключение): каталог пуст, путей сессии нет (известный предел, Q46 (а)).
  static final none = SessionSkills(SkillCatalog.empty, const []);

  final SkillCatalog catalog;
  final List<String> sessionRoots;

  /// Защищённые пути сессии: значение хоста плюс корни навыков и каталоги
  /// снимка (D9, D17). Без того и другого — поле хоста как есть.
  AgentConfigPaths? configPaths(AgentCoreServices services) {
    final dirs = [for (final s in catalog.skills) s.dir];
    if (sessionRoots.isEmpty && dirs.isEmpty) {
      return services.agentConfigPaths;
    }
    return (services.agentConfigPaths ??
            // Поля хоста нет: регистр файловой системы — по платформе хоста
            // (macOS и Windows его не различают), как у `agentConfigPathsFor`.
            AgentConfigPaths(
              paths: const [],
              caseInsensitive:
                  services.platform == 'macos' ||
                  services.platform == 'windows',
            ))
        .withSession(paths: sessionRoots, skillDirs: dirs);
  }
}

/// Читает при открытии корневой сессии файлы проекта и навыки.
///
/// Почему отдельно от рантайма: чтение не зависит от его состояния, а нужны
/// ему только порты хоста, настройки сессии и её папка. Сбой порта не должен
/// мешать открыть сессию, и это правило держится в одном месте.
///
/// Для чего: превращает ответы портов `ProjectFilesSource` и
/// `SkillFilesSource` в проверенные шаблоны, определения агентов, контекст
/// инструкций и каталог навыков; пишет диагностику без содержимого файлов
/// (design.md change `add-agent-project-files`, D14).
///
/// Как использовать: `RootSessionBuilder.build` создаёт загрузчик на одну
/// сессию и один раз зовёт [load] до подключения MCP. Отмена [cancel]
/// (`close()` сессии, `dispose()` рантайма) выбрасывает результат и бросает
/// `CancelledException`: сессия не создаётся.
final class SessionExtensionsLoader {
  SessionExtensionsLoader({
    required SessionId id,
    required String canonicalCwd,
    required bool cwdResolved,
    required CoreConfig settings,
    required AgentCoreServices services,
    required HostProfile profile,
    required ModelCatalog models,
    required Logger logger,
    required CancelToken cancel,
  }) : _id = id,
       _canonicalCwd = canonicalCwd,
       _settings = settings,
       _services = services,
       _profile = profile,
       _models = models,
       _logger = logger,
       _cancel = cancel,
       // Без раскрытого `realpath` доверия нет (D4, приоритет 1).
       _projectTrusted =
           cwdResolved &&
           settings.trustedProjects.any((root) => samePath(root, canonicalCwd));

  final SessionId _id;
  final String _canonicalCwd;
  final CoreConfig _settings;
  final AgentCoreServices _services;
  final HostProfile _profile;
  final ModelCatalog _models;
  final Logger _logger;
  final CancelToken _cancel;
  final bool _projectTrusted;

  /// Читает обе части параллельно (design.md change `add-agent-skills`, D1,
  /// D16): у каждой фазы свой таймер и свой дочерний токен, медленный корень
  /// навыков не отнимает у сессии `AGENTS.md`.
  Future<({SessionProjectFiles project, SessionSkills skills})> load() async {
    final project = _loadProjectFiles();
    final skills = _loadSkills();
    // `Future.wait`, а не `(…).wait`: при отмене вызывающий ждёт
    // `CancelledException`, а не `ParallelWaitError`.
    await Future.wait<Object>([project, skills]);
    return (project: await project, skills: await skills);
  }

  /// Читает файлы проекта сессии портом и собирает контекст инструкций
  /// (design.md change `add-agent-project-files`, D1, D4, D5, D6, D14).
  ///
  /// Загрузка — одна фаза до ответа `session/new`. Ошибки файлов порт
  /// возвращает диагностикой; непредвиденное исключение порта не роняет
  /// сессию (она создаётся без файлов), в лог идёт только тип исключения.
  /// Фаза ограничена [_phaseTimeout]: порт, не ответивший вовремя, даёт сессию
  /// без файлов и диагностику `timeout`. В лог не попадает ни содержимое
  /// файлов, ни фрагменты сообщений исключений (D14).
  Future<SessionProjectFiles> _loadProjectFiles() async {
    final source = _services.projectFiles;
    if (source == null) {
      return SessionProjectFiles.none;
    }
    final phase = await _boundedPhase<ProjectFiles>(
      (token) => source.load(
        ProjectFilesQuery(
          cwd: _canonicalCwd,
          projectTrusted: _projectTrusted,
          contextMaxBytes: _settings.projectContextMaxBytes,
          cancel: token,
        ),
      ),
    );
    final ProjectFiles files;
    switch (phase) {
      case PhaseTimedOut():
        _diagnostic(
          DiagnosticLevel.warning,
          _canonicalCwd,
          'timeout',
          'project files were not read within '
              '${_phaseTimeout.inSeconds} s; the session has none',
        );
        return SessionProjectFiles.none;
      case PhaseFailed(:final errorType):
        _diagnostic(
          DiagnosticLevel.error,
          _canonicalCwd,
          'unexpected',
          'project files could not be read: $errorType',
        );
        return SessionProjectFiles.none;
      case PhaseLoaded<ProjectFiles>(:final value):
        files = value;
    }
    for (final item in files.diagnostics) {
      _diagnostic(
        item.level,
        item.path,
        item.code,
        item.message,
        line: item.line,
        column: item.column,
      );
    }
    final context = assembleProjectContext(
      files.context,
      _settings.projectContextMaxBytes,
    );
    if (context != null) {
      _logger.log(
        LogLevel.info,
        'project_context.loaded',
        fields: {
          'session_id': _id.value,
          'files': [for (final file in context.files) file.path],
          'bytes': context.bytes,
          'truncated': context.truncated,
          'omitted': context.omitted,
          'root': files.contextRoot.name,
        },
      );
    }
    // Шаблоны команд: проверка ядром, диагностика без содержимого файлов
    // (D3, D14). Ошибка шаблона не прерывает создание сессии.
    final parsed = parseCommandTemplates(files.templates);
    for (final item in parsed.diagnostics) {
      _diagnostic(
        item.level,
        item.path,
        item.code,
        item.message,
        line: item.line,
        column: item.column,
      );
    }
    _logger.log(
      LogLevel.info,
      'commands.loaded',
      fields: {
        'session_id': _id.value,
        'count': parsed.templates.length,
        // «Читался ли каталог проекта»: каталог шаблонов проекта читается
        // только для доверенного проекта (D4).
        'project': _projectTrusted,
      },
    );
    // Определения агентов: та же проверка и тот же канал диагностики. Каталог
    // моделей сборки решает, существует ли модель определения (D10); тела
    // определений в лог не пишутся (D14).
    final agents = parseAgentDefinitions(files.agents, models: _models);
    for (final item in agents.diagnostics) {
      _diagnostic(
        item.level,
        item.path,
        item.code,
        item.message,
        line: item.line,
        column: item.column,
      );
    }
    _logger.log(
      LogLevel.info,
      'agents.loaded',
      fields: {
        'session_id': _id.value,
        'names': [for (final agent in agents.agents) agent.name],
      },
    );
    return SessionProjectFiles(
      context,
      parsed.templates,
      agents.sessionAgents,
      agents.subagentAgents,
    );
  }

  /// Читает навыки сессии портом и строит снимок каталога (design.md change
  /// `add-agent-skills`, D1, D10, D16; capability `agent-skills`, «Порт
  /// файлов навыков»).
  ///
  /// Почему отдельная фаза, а не часть [_loadProjectFiles]: свой таймаут 5 с и
  /// своя отмена. Порт не вызывается без `services.skillFiles` и при
  /// выключенной capability. Таймаут и исключение дают пустой снимок и
  /// `project_files.diagnostic` (`timeout` / `unexpected`, только тип
  /// исключения); отмена выбрасывает результат и бросает `CancelledException`.
  /// `skills.loaded` пишется лишь когда порт вернул результат. Тела навыков в
  /// лог не попадают.
  Future<SessionSkills> _loadSkills() async {
    final source = _services.skillFiles;
    if (source == null ||
        !_profile.isOn(HostCapability.skills) ||
        !_settings.skills.enabled) {
      return SessionSkills.none;
    }
    final phase = await _boundedPhase<SkillFiles>(
      (token) => source.loadSkills(
        SkillFilesQuery(
          cwd: _canonicalCwd,
          projectTrusted: _projectTrusted,
          extraRoots: _settings.skills.extraRoots,
          cancel: token,
        ),
      ),
    );
    final SkillFiles files;
    switch (phase) {
      case PhaseTimedOut():
        _diagnostic(
          DiagnosticLevel.warning,
          _canonicalCwd,
          'timeout',
          'skills were not read within '
              '${_phaseTimeout.inSeconds} s; the session has none',
        );
        return SessionSkills.none;
      case PhaseFailed(:final errorType):
        _diagnostic(
          DiagnosticLevel.error,
          _canonicalCwd,
          'unexpected',
          'skills could not be read: $errorType',
        );
        return SessionSkills.none;
      case PhaseLoaded<SkillFiles>(:final value):
        files = value;
    }
    final catalog = parseSkills(
      files,
      _settings.skills,
      rules: _settings.permissions.rules,
    );
    for (final item in [...files.diagnostics, ...catalog.diagnostics]) {
      _diagnostic(
        item.level,
        item.path,
        item.code,
        item.message,
        line: item.line,
        column: item.column,
      );
    }
    _logger.log(
      LogLevel.info,
      'skills.loaded',
      fields: {
        'session_id': _id.value,
        'count': catalog.skills.length,
        'names': [for (final skill in catalog.skills) skill.name],
        // «Читались ли корни проекта» (D13): как `commands.loaded`.
        'project': _projectTrusted,
      },
    );
    // Лог усечения каталога — один раз на сессию при открытии (создание и
    // `session/load`): секция одинакова на каждом шаге, повтор был бы шумом
    // (D6, D17). Считает та же функция, что строит секцию промпта.
    if (catalog.modelVisible.isNotEmpty) {
      final entries = skillsCatalogEntries(
        catalog.modelVisible,
        _settings.skills.catalogMaxChars,
      );
      if (entries.shortened + entries.omitted > 0) {
        _logger.log(
          LogLevel.warning,
          'skills.catalog.truncated',
          fields: {
            'session_id': _id.value,
            'shortened': entries.shortened,
            'omitted': entries.omitted,
          },
        );
      }
    }
    return SessionSkills(catalog, files.sessionRoots);
  }

  /// Общая ограниченная фаза открытия сессии (файлы проекта, навыки):
  /// гонка «ответ порта / отмена сессии / таймаут» на одном `Completer`, чтобы
  /// исправления гонки не расходились между фазами (design.md change
  /// `add-agent-skills`, D16).
  ///
  /// [run] получает дочерний токен: по таймауту он отменяется, и порт
  /// перестаёт читать. Возвращает [PhaseLoaded], [PhaseTimedOut] или
  /// [PhaseFailed] (исключение порта, только его тип). Отмена [_cancel]
  /// (закрытие сессии, `dispose()`) выбрасывает результат и бросает
  /// `CancelledException`. Таймер и дочерний токен освобождаются всегда.
  Future<PhaseOutcome<T>> _boundedPhase<T>(
    Future<T> Function(CancelToken token) run,
  ) async {
    final loadCancel = CancelTokenSource(parent: _cancel);
    final outcome = Completer<T?>();
    void giveUp() {
      if (!outcome.isCompleted) {
        outcome.complete(null);
      }
    }

    final timer = _services.clock.timer(_phaseTimeout, giveUp);
    unawaited(_cancel.onCancel.then((_) => giveUp()));
    unawaited(
      Future.sync(() => run(loadCancel.token)).then(
        (value) {
          if (!outcome.isCompleted) {
            outcome.complete(value);
          }
        },
        onError: (Object error, StackTrace stack) {
          if (!outcome.isCompleted) {
            outcome.completeError(error, stack);
          }
        },
      ),
    );
    try {
      final result = await outcome.future;
      _cancel.throwIfCancelled();
      if (result == null) {
        loadCancel.cancel();
        return const PhaseTimedOut();
      }
      return PhaseLoaded<T>(result);
    } on CancelledException {
      rethrow;
    } on Object catch (error) {
      _cancel.throwIfCancelled();
      // Только тип: текст может содержать пути и фрагменты файлов (D14).
      return PhaseFailed('${error.runtimeType}');
    } finally {
      timer.cancel();
      loadCancel.dispose();
    }
  }

  /// Диагностика обеих фаз: место и код, без содержимого файлов (D14).
  void _diagnostic(
    DiagnosticLevel level,
    String path,
    String code,
    String message, {
    int? line,
    int? column,
  }) => _logger.log(
    level == DiagnosticLevel.info ? LogLevel.debug : LogLevel.warning,
    'project_files.diagnostic',
    fields: {
      'session_id': _id.value,
      'path': path,
      'line': line,
      'column': column,
      'code': code,
      'message': message,
    },
  );
}
