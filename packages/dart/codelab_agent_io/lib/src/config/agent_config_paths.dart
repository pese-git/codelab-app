/// Файлы конфигурации агента: что наблюдает `ConfigWatcher` и что защищает
/// политика разрешений (design.md change `add-config-writer-and-reload`, D7,
/// D8, «Пути конфигурации агента для PERM-11»; PERM-11, `agent-core-
/// architecture` §7.6.1).
///
/// Почему одна функция на оба списка: «что агент перечитывает на лету, то
/// модель не правит без человека». Два независимых вычисления разошлись бы
/// (новый слой конфига попал бы в наблюдатель, но не под защиту), поэтому
/// [agentConfigPathsFor] строится поверх [watchedConfigFiles] по тем же
/// входам, что у `ConfigLoader.load`.
///
/// Как использовать: `AgentHost` и открыватель `codelab_embedded` вызывают
/// [agentConfigPathsFor] один раз при сборке и кладут результат в
/// `AgentCoreServices.agentConfigPaths`; `ConfigWatcher` берёт список из
/// [watchedConfigFiles].
library;

import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';

import '../env/local_host_paths.dart';
import '../project/skill_roots.dart';
import 'config_link_containment.dart' show projectLayerFiles;

export '../project/skill_roots.dart' show hostSkillRoot, projectSkillSubdirs;
import 'config_loader.dart';
import 'config_paths.dart' show canonicalDirectory;

/// Файлы, которые загрузчик читает или прочитал бы (D7), в порядке слоёв.
///
/// Для чего: `$CODELAB_HOME/config.yaml`; файл `--config`/`CODELAB_CONFIG`
/// (относительный — от корня запуска); `<корень запуска>/.codelab/
/// config.yaml` и `config.local.yaml`, в том числе ещё не созданные;
/// `$CODELAB_HOME/secrets.yaml` при [secretsFile] (`secrets.backend: file`).
///
/// Как использовать: параметры — те же, что у `ConfigLoader.load`; [cwd]
/// канонизируется, как у загрузчика. Пути лексические, без разбора ссылок
/// (наблюдателю нужен путь, который пишет писатель). Неверный
/// `CODELAB_HOME` бросает `ConfigUsageException`, как загрузчик.
///
/// [hostPaths] — стиль хоста для абсолютности явного файла (`--config`,
/// `CODELAB_CONFIG`; D6 «`isAbsoluteConfigPath`»): относительный путь
/// клеится к корню так же, как у загрузчика. `null` — `localHostPaths`.
List<String> watchedConfigFiles({
  required String cwd,
  required Map<String, String> environment,
  String? extraConfig,
  bool secretsFile = false,
  HostPaths? hostPaths,
}) => [
  for (final (path, _) in _watchedWithSources(
    cwd: cwd,
    environment: environment,
    extraConfig: extraConfig,
    secretsFile: secretsFile,
    hostPaths: hostPaths,
  ))
    path,
];

/// Те же файлы, что [watchedConfigFiles], вместе с ключом источника для
/// `ConfigUsageException` PERM-11 (`CODELAB_HOME`, `--config`, `cwd`): путь
/// сообщением не называется, а источник говорит пользователю, что исправить.
List<(String path, String source)> _watchedWithSources({
  required String cwd,
  required Map<String, String> environment,
  String? extraConfig,
  bool secretsFile = false,
  HostPaths? hostPaths,
}) {
  final home = codelabHomeOf(environment);
  final root = canonicalDirectory(cwd);
  final fromFlag = _nonEmpty(extraConfig);
  final explicit = fromFlag ?? _nonEmpty(environment['CODELAB_CONFIG']);
  return [
    ('$home/config.yaml', 'CODELAB_HOME'),
    if (explicit != null)
      (
        isAbsoluteConfigPath(explicit, hostPaths: hostPaths)
            ? explicit
            : '$root/$explicit',
        fromFlag != null ? '--config' : 'CODELAB_CONFIG',
      ),
    // Пути проектных слоёв строит `projectLayerFiles` (8.5): источник файлов
    // с признаком слоя сравнивает не строки разных видов, а те же значения.
    for (final path in projectLayerFiles(cwd)) (path, 'cwd'),
    if (secretsFile) ('$home/secrets.yaml', 'CODELAB_HOME'),
  ];
}

/// Путь ядра для защищаемого файла PERM-11: каноническая форма, иначе
/// лексическая, иначе `ConfigUsageException` (design.md change
/// `unify-host-paths`, D6 «Ошибка `realpath`»; spec agent-configuration «Пути
/// PERM-11 без пропуска»).
///
/// Почему не пропуск: список защищает конфигурацию агента от записи моделью;
/// элемент, выпавший из списка, лишил бы защиты (fail-open), в отличие от
/// `trusted_projects`, где отказ лишает доверия. Поэтому, если каноническая
/// форма не переводится (junction на UNC), берётся лексическая; если не
/// переводится и она (`$CODELAB_HOME`, `HOME`, абсолютный корень навыков —
/// UNC или недопустимый сегмент), хост не собирается.
///
/// Как использовать: [canonical] — результат раскрытия ссылок
/// (`canonicalPath`, может начинаться с `\\?\`, поэтому идёт через
/// `toCoreResolved`), [lexical] — абсолютный путь без разбора ссылок
/// (`File(p).absolute.path`: вход клиента или конфигурации, поэтому `toCore`).
/// [source] — ключ источника для проблемы; путь в текст не попадает: он уходит
/// в stderr и журнал.
String protectedCorePath(
  String canonical,
  String lexical, {
  required HostPaths hostPaths,
  required String source,
}) =>
    protectedCorePathOrNull(canonical, lexical, hostPaths: hostPaths) ??
    (throw _unsupportedHostPath(source));

/// Тот же выбор формы, что у [protectedCorePath], но без исключения: `null` —
/// непредставимы обе формы.
///
/// Почему отдельная функция: корни навыков сессии (`SkillFiles.sessionRoots`)
/// считает загрузчик во время открытия сессии, и исключение там привело бы к
/// сессии без корней навыков — fail-open; загрузчик оставляет элемент как есть
/// и сообщает диагностику (D6 «Ошибка `realpath`»). Хост при сборке по-прежнему
/// использует [protectedCorePath] и не собирается.
String? protectedCorePathOrNull(
  String canonical,
  String lexical, {
  required HostPaths hostPaths,
}) {
  if (hostPaths.toCoreResolved(canonical) case Ok(:final value)) {
    return value;
  }
  if (hostPaths.toCore(lexical) case Ok(:final value)) {
    return value;
  }
  return null;
}

ConfigUsageException _unsupportedHostPath(String source) =>
    ConfigUsageException(
      'the path of $source is not supported on this host: '
      'UNC, device or invalid Windows path',
      source: source,
    );

/// Пути конфигурации агента для политики разрешений (PERM-11, D8).
///
/// Почему канонические: политика сравнивает цель `write`/`edit` после
/// канонизации `BoundedEnv`, а `$CODELAB_HOME/config.yaml` может быть ссылкой
/// на `~/dotfiles/codelab.yaml` — цель ссылки и есть тот файл, который
/// правит инструмент (agent-permissions «Символическая ссылка»).
///
/// Для чего: [watchedConfigFiles] плюс каталоги `$CODELAB_HOME/agents` и
/// `prompts` (паритет с проектными `.codelab/agents/**`, `prompts/**`). Пути
/// абсолютные, `~` раскрыт, ссылки раскрыты по самому глубокому
/// существующему предку (так же для ещё не созданных файлов).
/// `expansions` — `HOME` и `CODELAB_HOME` окружения хоста для раскрытия в
/// командах `exec`; они лексические: так их видит оболочка.
///
/// Как использовать: [caseInsensitive] — признак файловой системы без
/// учёта регистра; без него — по платформе (macOS и Windows). Ссылка, цель
/// которой ещё не существует, не раскрывается (`realpath` её не видит):
/// остаток пути берётся как есть.
///
/// Корни навыков (design.md change `add-agent-skills`, D9, D17; Q9, Q16,
/// Q27): `$CODELAB_HOME/skills`, `<userHome>/.agents/skills` и элементы
/// [skillExtraRoots] — абсолютные и `~`/`~/…` (раскрыты в домашний каталог
/// процесса); относительные, `~user/…` и `<scheme>://` пропускаются. Корни
/// защищены с поддеревом, существуют они или нет, независимо от доверия
/// проекту. Корни, зависящие от `cwd` сессии, даёт [sessionSkillRootsFor].
AgentConfigPaths agentConfigPathsFor({
  required String cwd,
  required Map<String, String> environment,
  String? extraConfig,
  bool? caseInsensitive,
  List<String> skillExtraRoots = const [],
  HostPaths? hostPaths,
}) {
  final style = hostPaths ?? localHostPaths;
  final home = codelabHomeOf(environment);
  final files = <(String path, String source)>[
    ..._watchedWithSources(
      cwd: cwd,
      environment: environment,
      extraConfig: extraConfig,
      // Защита не зависит от `secrets.backend`: файл остаётся под PERM-11 и
      // тогда, когда бэкенд позже переключат на `file` (решение пользователя
      // 2026-11-03); наблюдение (`watchedConfigFiles`) зависит от бэкенда.
      secretsFile: true,
      hostPaths: style,
    ),
    // PERM-11 (design.md change `optional-default-model`, D7): память
    // последней модели влияет на выбор модели следующих сессий, поэтому
    // инструмент записи не должен её править. В наблюдатель путь не входит:
    // это не конфиг, перезагрузки по нему нет.
    ('$home/state/last-model.json', 'CODELAB_HOME'),
    // Весь каталог `state/`: производное состояние агента, как `agents` и
    // `prompts`, защищается поддеревом.
    ('$home/state', 'CODELAB_HOME'),
    ('$home/agents', 'CODELAB_HOME'),
    ('$home/prompts', 'CODELAB_HOME'),
  ];
  final userHome = userHomeOf(environment);
  files.addAll([
    ('$home/skills', 'CODELAB_HOME'),
    if (userHome != null) ('$userHome/.agents/skills', 'HOME'),
    for (final raw in skillExtraRoots)
      if (hostSkillRoot(raw, userHome, style) case final root?)
        // `toCore` строки ДО обращения к диску: `/c/skills` (от корня диска)
        // на Windows `canonicalPath` раскрыл бы от текущего диска, и PERM-11
        // защитил бы не тот путь (D6, `rootRelative`).
        (
          _requireCoreForm(root, style, 'skills.extra_roots'),
          'skills.extra_roots',
        ),
  ]);
  // Для файлов состояния кладутся и лексический, и канонический путь:
  // `FileLastModelStore.write` заменяет ссылку обычным файлом (`rename`), и
  // защита только по канонической цели перестала бы действовать (PERM-11).
  final lexical = {'$home/state/last-model.json', '$home/state'};
  final paths = <String>{
    for (final (file, source) in files) ...[
      protectedCorePath(
        canonicalPath(file),
        lexicalHostPath(file, style),
        hostPaths: style,
        source: source,
      ),
      // Лексическая форма — отдельным элементом, а не откатом: она нужна и при
      // успешной канонической (замена ссылки обычным файлом).
      if (lexical.contains(file))
        // Лексическая строка — вход хоста, а не результат `realpath`, поэтому
        // `toCore`, а не `toCoreResolved` (`\\?\` в ней остался бы `device`).
        switch (style.toCore(lexicalHostPath(file, style))) {
          Ok(:final value) => value,
          Err() => throw _unsupportedHostPath(source),
        },
    ],
  };
  return AgentConfigPaths(
    paths: paths,
    expansions: {
      if (userHome != null) 'HOME': _expansion(style, userHome, 'HOME'),
      'CODELAB_HOME': _expansion(style, home, 'CODELAB_HOME'),
    },
    caseInsensitive: caseInsensitive ?? (Platform.isMacOS || style.isWindows),
  );
}

/// Строка хоста [hostPath] переводится стилем в путь ядра, иначе
/// `ConfigUsageException` (fail-closed, D6): `rootRelative`, `driveRelative`,
/// UNC, устройство и недопустимый сегмент не раскрываются средствами ОС.
String _requireCoreForm(String hostPath, HostPaths hostPaths, String source) =>
    hostPaths.toCore(hostPath) is Ok
    ? hostPath
    : throw _unsupportedHostPath(source);

/// Значение для раскрытия `$HOME`/`$CODELAB_HOME` в командах `exec`: путь
/// ядра, как его видит политика; непредставимый — `ConfigUsageException` с
/// ключом источника (тот же fail-closed, что у [protectedCorePath]).
String _expansion(HostPaths hostPaths, String hostPath, String source) =>
    switch (hostPaths.toCore(hostPath)) {
      Ok(:final value) => value,
      Err() => throw _unsupportedHostPath(source),
    };

String? _nonEmpty(String? value) =>
    value == null || value.isEmpty ? null : value;

/// Корни навыков, зависящие от `cwd` сессии (PERM-11, D9, D17, Q27):
/// `<уровень>/.codelab/skills` и `<уровень>/.agents/skills` для уровней от
/// [cwd] до корня git (без репозитория — только [cwd]; не выше 64 уровней),
/// затем относительные элементы [extraRoots], разрешённые от [cwd].
///
/// Почему: эти корни зависят от папки сессии, поэтому их нельзя положить в
/// поле хоста `agentConfigPaths`; рантайм добавляет их к политике сессии
/// (`AgentConfigPaths.withSession`). Защита не зависит от доверия проекту и
/// от существования каталога.
///
/// Как использовать: пути канонические (ссылки раскрыты по самому глубокому
/// существующему предку), в POSIX-виде ядра. Абсолютные и `~`-элементы
/// не входят — их даёт [agentConfigPathsFor] (вопрос B3: `environment` не
/// нужен). Подъём к корню git — тот же `projectLevels`, что у загрузчика (`.git` —
/// каталог или файл, ссылка маркером не считается); [cwd] — в форме ядра.
Future<List<String>> sessionSkillRootsFor({
  required String cwd,
  List<String> extraRoots = const [],
  HostPaths? hostPaths,
}) async {
  final style = hostPaths ?? localHostPaths;
  // Подъём — тот же, что у загрузчика (`projectLevels`): списки не расходятся.
  final (:levels, found: _, limitHit: _) = projectLevels(cwd, hostPaths: style);
  final start = levels.last;
  final roots = <String>[
    // Порядок приоритета: от `cwd` вверх.
    for (final level in levels.reversed)
      for (final sub in projectSkillSubdirs)
        '${level == '/' ? '' : level}/$sub',
    for (final raw in extraRoots)
      if (isRelativeSkillRoot(raw, style)) '${start == '/' ? '' : start}/$raw',
  ];
  return [
    // Корни в форме ядра: в `dart:io` — через форму хоста и обратно. Корень,
    // непредставимый на хосте (`/` без диска), остаётся как есть: окружение
    // к нему всё равно не обратится (`toHost` даёт `null`), а лексическая
    // форма и есть путь ядра (D6 «Ошибка realpath»).
    for (final root in roots)
      if (style.toHost(root) case final host?)
        protectedCorePath(
          canonicalPath(host),
          lexicalHostPath(host, style),
          hostPaths: style,
          source: 'cwd',
        )
      else
        root,
  ];
}
