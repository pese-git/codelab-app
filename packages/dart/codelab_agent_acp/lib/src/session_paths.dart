import 'package:codelab_agent_core/codelab_agent_core.dart';

/// Исходящие пути сессии: путь ядра → путь хоста для клиента ACP.
///
/// Почему: ядро держит пути в форме `/c/proj`, а клиент на Windows сравнивает
/// пути со своим `cwd` в форме `C:\proj`. Пока перевода не было, клиент получал
/// `/c/proj/a.dart` и не находил файл (design.md change `unify-host-paths`,
/// D6, «Исходящие пути»).
///
/// Для чего: единственная функция пакета «исходящий путь сессии» (D14). Её
/// вызывают проекция событий (`ToolCallLocation.path`, `Diff.path`), шлюз
/// разрешений, повтор истории `session/load`, `SessionInfo.cwd` и
/// `AcpClientExecutionEnv` (`fs/*`, `terminal/create`). Правило перевода живёт
/// в `HostPaths` ядра, здесь — только выбор регистра буквы диска и реакция на
/// непредставимый путь.
///
/// Как использовать: соединение создаёт [SessionPaths] один раз на сессию
/// (`session/new`, `session/load`) и раздаёт один экземпляр мосту, шлюзу и env.
/// [path] — для кадров, где непредставимое значение уходит как есть, [tryPath]
/// — где оно должно остановить действие (env).
final class SessionPaths {
  SessionPaths({
    required this.hostPaths,
    required this.root,
    required this.logger,
    required this.sessionId,
    this.driveLetter,
  });

  /// Стиль путей хоста сервера (D7).
  final HostPaths hostPaths;

  /// Корень сессии в форме ядра (`cwd` сессии).
  final String root;

  final Logger logger;

  /// Id сессии для логов; вычисляется в момент записи, потому что у
  /// `session/new` id появляется после `createSession`.
  final String Function() sessionId;

  /// Буква диска `cwd` запроса, открывшего сессию, в её регистре (D14).
  ///
  /// Почему буква клиента: клиентская проверка containment `fs/*`
  /// (`codelab_client_acp`, `fs_access.dart`) сравнивает строки с учётом
  /// регистра, а `toHost` всегда отдаёт заглавную. Клиент с `cwd` `c:\proj`
  /// отказал бы пути `C:\proj\a.dart` как лежащему вне рабочей папки.
  /// Меняется при `session/load` в уже открытую сессию (клиент мог сменить
  /// регистр).
  String? driveLetter;

  /// Буква диска из `cwd` запроса; `null` на POSIX-хосте и при отказе
  /// перевода. Вызывается только для `cwd`, который `toCore` уже принял.
  static String? letterOf(HostPaths hostPaths, String hostCwd) =>
      hostPaths.isWindows && hostCwd.isNotEmpty ? hostCwd[0] : null;

  /// Путь для клиента; непредставимый на хосте уходит как есть с
  /// предупреждением (D6: `Diff.path`, `locations`, `SessionInfo.cwd`).
  String path(String corePath, String field) =>
      tryPath(corePath, field) ?? corePath;

  /// Путь для клиента или `null`, если он на хосте непредставим.
  ///
  /// Проверка сегментов `toHost` не обходится: подмена буквы выполняется
  /// только над уже допустимым результатом. Путь внутри корня сессии получает
  /// букву корня (D14), остальные пути — заглавную. На POSIX-хосте `toHost`
  /// тождественен и буква не применяется.
  ///
  /// `null` пишет `acp.path.unrepresentable` (`warning`, поля `field` и
  /// `session_id`, без самого пути: D10).
  String? tryPath(String corePath, String field) {
    final host = hostPaths.toHost(corePath);
    if (host == null) {
      logger.log(
        LogLevel.warning,
        'acp.path.unrepresentable',
        fields: {'field': field, 'session_id': sessionId()},
      );
      return null;
    }
    final letter = driveLetter;
    // Пути ядра нормализованы (иначе `toHost` вернул бы `null`), поэтому
    // «внутри корня» — совпадение или префикс по границе сегмента.
    if (hostPaths.isWindows &&
        letter != null &&
        host.length >= 2 &&
        host[1] == ':' &&
        letter.toLowerCase() == host[0].toLowerCase() &&
        _inside(root, corePath)) {
      return '$letter${host.substring(1)}';
    }
    return host;
  }

  /// «Внутри корня» для путей ядра. Повторяет `isInside` ядра
  /// (`util/posix_path.dart`) намеренно: он не экспортирован из барреля
  /// `codelab_agent_core`, а расширять публичный API ядра ради одной строки не
  /// стоит (`public_api`-тест ядра). Семантика та же: совпадение или префикс
  /// по границе сегмента, корень `/` содержит всё. Менять оба места вместе.
  static bool _inside(String root, String path) =>
      path == root || path.startsWith(root == '/' ? '/' : '$root/');
}
