/// Правило доверия к папке проекта, общее для `config check` и моста
/// (design.md change `add-settings-agents-modes`, D7; SETUP-8; CFG-3, D4 change
/// `add-agent-project-files`; папка вне модели путей — change
/// `unify-host-paths`, D6 «Папка пользователя в адаптерах»).
library;

import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';

import '../env/local_execution_env.dart';
import '../env/local_host_paths.dart';
import '../env/working_directory.dart';

/// Канонический путь папки проекта и её доверие.
///
/// [cwd] — путь ядра (`/c/proj` на Windows) или `null`, если папка вне модели
/// путей ([problem] тогда — текст причины без пути, `trusted` — `false`).
typedef ProjectTrust = ({String? cwd, bool trusted, String? problem});

/// Папка как её видит ОС и причина, по которой она вне модели путей (D6
/// «Папка пользователя в адаптерах»).
///
/// Почему не просто `Directory(folder).absolute.path`: на другом стиле, чем у
/// процесса (тест `HostPaths.windows` на Linux), `.absolute` приклеил бы к
/// `\\server\share\proj` текущий каталог и причина `UNC` потерялась бы.
/// Поэтому строка, которую стиль уже читает как абсолютную или отклоняет по
/// существу (UNC, устройство, сегмент), берётся как есть, а относительная
/// достраивается до абсолютной средствами ОС.
///
/// Как использовать: вызывают `projectTrustAt`, `loadProjectExtensions` и
/// `agentDefinitionRowsAt` до создания `LocalExecutionEnv`; непустой
/// `problem` — результат «недоверенный, без канонизации».
({String shown, String? problem}) projectFolderOf(
  String folder,
  HostPaths hostPaths,
) {
  var shown = folder;
  if (hostPaths.toCore(folder) case Err(:final error)) {
    switch (error.reason) {
      case HostPathRejection.empty ||
          HostPathRejection.notAbsolute ||
          HostPathRejection.driveRelative ||
          HostPathRejection.rootRelative:
        shown = Directory(folder).absolute.path;
      case _:
        break;
    }
  }
  return (shown: shown, problem: workingDirectoryProblem(shown, hostPaths));
}

/// Разрешает [folder] через `realpath` и сверяет с `trusted_projects`.
///
/// Почему одна функция: доверие решает, прочитает ли агент определения и
/// файлы проекта, и `config check`, и страница настроек должны отвечать
/// одинаково (SETUP-8). Fail-closed: путь, который не разрешился, —
/// недоверенный, а `cwd` остаётся абсолютным путём ядра без канонизации;
/// папка, которую стиль [hostPaths] не переводит, — недоверенная с
/// `problem` и без `cwd` (путь ядра для неё не существует).
///
/// Как использовать: `await projectTrustAt(config: …, folder: dir,
/// environment: env)`; `cwd` передаётся порту чтения файлов, `trusted` —
/// `projectTrusted` запроса, `problem` показывается пользователю.
/// [hostPaths] — стиль путей хоста (по умолчанию `localHostPaths`; тест
/// подставляет другой).
Future<ProjectTrust> projectTrustAt({
  required CoreConfig config,
  required String folder,
  required Map<String, String> environment,
  HostPaths? hostPaths,
}) async {
  final style = hostPaths ?? localHostPaths;
  final (:shown, :problem) = projectFolderOf(folder, style);
  if (problem != null) {
    return (cwd: null, trusted: false, problem: problem);
  }
  final local = LocalExecutionEnv(
    cwd: shown,
    hostEnvironment: environment,
    hostPaths: style,
  );
  // `realpath` принимает только путь ядра (D6 «LocalExecutionEnv»), поэтому
  // идёт `local.cwd`, а не строка хоста `shown`.
  switch (await local.realpath(local.cwd)) {
    case Ok(:final value):
      return (
        cwd: value,
        // Элементы `trusted_projects` — пути ядра (D6 «Папка пользователя в
        // адаптерах»), как и `value`: сравнение по компонентам, не по строке.
        trusted: config.trustedProjects.any((r) => samePath(r, value)),
        problem: null,
      );
    case Err():
      return (cwd: local.cwd, trusted: false, problem: null);
  }
}
