/// Строки определений агентов по настоящим каталогам (design.md change
/// `add-settings-agents-modes`, D7, D11).
///
/// Тесты — `test/io/agent_definition_rows_at_test.dart`.
library;

import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart'
    show
        CancelToken,
        DiagnosticLevel,
        ExtensionDiagnostic,
        HostPaths,
        builtinSubagentTypes;
import 'package:codelab_agent_io/codelab_agent_io.dart'
    show
        AgentDefinitionsReport,
        LocalExecutionEnv,
        ProjectFilesLoader,
        codelabHomeOf,
        loadAgentDefinitions,
        projectTrustAt,
        userHomeOf;

import '../access/settings_access.dart';
import '../config/agent_config_store.dart';
import '../views/agent_definition_row_view.dart';

/// Результат [agentDefinitionRowsAt].
///
/// Как использовать: клиент показывает [rows], InfoBar по [diagnostics]
/// (`untrusted_project`) и [timedOut], а наличие каталогов берёт из
/// [userDirectoryExists] и [projectDirectoryExists] — сам файловую систему не
/// проверяет.
final class AgentDefinitionRows {
  const AgentDefinitionRows({
    required this.rows,
    required this.diagnostics,
    required this.timedOut,
    required this.projectTrusted,
    required this.userDirectory,
    required this.userDirectoryExists,
    this.projectDirectory,
    this.projectDirectoryExists = false,
  });

  final List<AgentDefinitionRowView> rows;
  final List<ExtensionDiagnostic> diagnostics;

  /// Папка проекта в `trusted_projects` (то же значение, что ушло в
  /// `loadAgentDefinitions`); `false` и без папки. Клиент смотрит на него, а не
  /// на диагностику `untrusted_project`.
  final bool projectTrusted;

  /// Чтение не уложилось в тайм-аут; [rows] — только встроенные строки.
  final bool timedOut;

  /// `$CODELAB_HOME/agents` (абсолютный путь с раскрытым `~`).
  final String userDirectory;
  final bool userDirectoryExists;

  /// `<проект>/.codelab/agents`; `null` — папки проекта нет.
  final String? projectDirectory;
  final bool projectDirectoryExists;
}

/// Читает определения функцией `codelab_agent_io`, общей с `config check`, и
/// строит строки. Каталоги не создаёт; существование каталога проверяется по
/// раскрытой ссылке: каталог-ссылка существует (агент читает определения через
/// неё же), битая ссылка — нет (D21 change `add-settings-agents-modes`).
///
/// Дом — `access.paths.codelabHome` (профиль важнее окружения клиента, как у
/// `FileAgentConfigStore`). Доверие — как у `config check`: канонический путь
/// папки входит в `trusted_projects` итогового конфига; путь, который не
/// разрешился, недоверенный. Без `loaded.config` в снимке читать нечего:
/// возвращаются только встроенные строки. Исключение источника не скрывается —
/// клиент переводит его в состояние (D11).
///
/// Папка вне модели путей хоста (UNC, недопустимый сегмент): проект не
/// читается, `projectTrusted: false`, в диагностике — причина без пути, исключения
/// нет (D6 «Папка пользователя в адаптерах», change `unify-host-paths`).
/// [hostPaths] — стиль путей хоста, по умолчанию `localHostPaths`; шов тестов.
Future<AgentDefinitionRows> agentDefinitionRowsAt({
  required AgentConfigSnapshot snapshot,
  required EditableSettings access,
  required Map<String, String> env,
  Duration timeout = const Duration(seconds: 5),
  CancelToken? cancel,
  HostPaths? hostPaths,
}) async {
  final environment = {...env, 'CODELAB_HOME': access.paths.codelabHome};
  final home = codelabHomeOf(environment);
  final folder = access.paths.projectDir;
  final userDirectory = '$home/agents';
  final config = snapshot.loaded.config;

  var report = const AgentDefinitionsReport();
  var trusted = false;
  // Каталог проекта — от канонического `cwd`: пути файлов определений
  // приходят от него же, и клиент сопоставляет с ними `dirname` (D21).
  var projectRoot = folder;
  String? folderProblem;
  if (config != null) {
    String? cwd;
    if (folder != null) {
      final trust = await projectTrustAt(
        config: config,
        folder: folder,
        environment: environment,
        hostPaths: hostPaths,
      );
      cwd = trust.cwd;
      projectRoot = trust.cwd;
      trusted = trust.trusted;
      folderProblem = trust.problem;
    }
    // Папка вне модели путей (`problem`): проект не читается, окружение
    // создаётся от `home` (D6 «Папка пользователя в адаптерах»).
    report = await loadAgentDefinitions(
      config: config,
      cwd: cwd,
      projectTrusted: trusted,
      source: ProjectFilesLoader(
        home: home,
        userHome: userHomeOf(environment),
        hostPaths: hostPaths,
        local: LocalExecutionEnv(
          cwd: cwd ?? home,
          hostEnvironment: environment,
          hostPaths: hostPaths,
        ),
      ),
      timeout: timeout,
      cancel: cancel,
      contextMaxBytes: 0,
    );
    if (folderProblem != null) {
      report = AgentDefinitionsReport(
        definitions: report.definitions,
        diagnostics: [
          ExtensionDiagnostic(
            path: folder!,
            level: DiagnosticLevel.warning,
            code: 'unsupported_project_root',
            message: folderProblem,
          ),
          ...report.diagnostics,
        ],
        timedOut: report.timedOut,
      );
    }
  }

  final projectDirectory = projectRoot == null
      ? null
      : '$projectRoot/.codelab/agents';
  return AgentDefinitionRows(
    rows: agentDefinitionRowsOf(
      definitions: report.definitions,
      diagnostics: report.diagnostics,
      builtins: builtinSubagentTypes(),
      subagentsEnabled: config?.subagents.enabled ?? true,
    ),
    diagnostics: report.diagnostics,
    timedOut: report.timedOut,
    projectTrusted: trusted,
    userDirectory: userDirectory,
    userDirectoryExists: await _isDirectory(userDirectory),
    projectDirectory: projectDirectory,
    projectDirectoryExists: projectDirectory == null
        ? false
        : await _isDirectory(projectDirectory),
  );
}

/// Каталог ли [path] после раскрытия ссылки (D21).
Future<bool> _isDirectory(String path) async =>
    await FileSystemEntity.type(path) == FileSystemEntityType.directory;
