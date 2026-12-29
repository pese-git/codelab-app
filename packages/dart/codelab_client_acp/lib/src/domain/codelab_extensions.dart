import 'domain_models.dart';

/// Версия каждого расширения CodeLab, данные которого понимает клиент.
const _supportedExtensionVersion = 1;

/// Блок `clientCapabilities._meta`, которым CodeLab объявляет расширения.
///
/// Почему: клиент CodeLab понимает данные `_meta.codelab.task`,
/// `_meta.codelab.subagent` и вызовы потомков, а ACP разрешает объявлять
/// такое расширение только в `_meta` capability-объектов (`15-Extensibility.md`;
/// design.md change `add-subagents-and-tasks`, D9, D21).
///
/// Состав растёт вместе с поддержкой: сейчас клиент объявляет `tasks` и
/// `subagents` (строка `agent`, итог, запрос потомка; итерация 2, задача 2.9a)
/// и `subagentToolCalls` (дерево вызовов потомков; итерация 5, задача 5.4:
/// клиент показывает их вложенными строками, поэтому агент вправе слать кадры
/// потомков с `_meta.codelab.parentToolCallId`) и `usage` (уведомление
/// `_codelab/session/usage`, change `add-usage-extension`, D3, D21 Т1: агент
/// шлёт снимки расхода только объявившему клиенту) и `sessionActions`
/// (`_codelab/session/rename|archive|delete`, change
/// `add-session-management-actions`, D3: агент подтверждает его эхом и
/// только тогда отдаёт `archived` в `session/list` и `session_info_update`).
///
/// Ключ `background` (вывод фоновых задач агента, change
/// `stream-background-job-output`, D14, D17) в эту константу НЕ входит:
/// клиент объявляет его только по флагу хоста `showBackgroundOutput`, потому
/// что хост без показа вывода (терминальный клиент, Q10) не должен получать
/// поток. Ключ добавляет [codelabClientExtensionsMetaFor].
///
/// Для чего: `initialize` кладёт его в `ClientCapabilities.meta`; агент
/// отвечает блоком объявлений, только если этот объект пришёл. Других
/// полей вне `_meta` для этого нет.
const Map<String, Object?> codelabClientExtensionsMeta = {
  'codelab': {
    'tasks': {'version': _supportedExtensionVersion},
    'subagents': {'version': _supportedExtensionVersion},
    'subagentToolCalls': {'version': _supportedExtensionVersion},
    'usage': {'version': _supportedExtensionVersion},
    'sessionActions': {'version': _supportedExtensionVersion},
  },
};

/// Блок `clientCapabilities._meta` для `initialize` с учётом флага хоста.
///
/// Почему: `background` объявляется только тем хостом, который показывает
/// вывод (D17); остальные ключи общие для всех клиентов.
///
/// Как использовать: [showBackgroundOutput] `false` возвращает
/// [codelabClientExtensionsMeta] как есть.
///
/// [terminal] — соединение объявляет `clientCapabilities.terminal: true`;
/// только тогда клиент объявляет `terminalEvents` (change
/// `stream-background-job-output`, D4). Ключ не входит в
/// [codelabClientExtensionsMeta]: он зависит от соединения, а не от хоста, и
/// не зависит от [showBackgroundOutput] (оба ключа объявляются независимо).
Map<String, Object?> codelabClientExtensionsMetaFor({
  required bool showBackgroundOutput,
  bool terminal = false,
}) {
  if (!showBackgroundOutput && !terminal) {
    return codelabClientExtensionsMeta;
  }
  return {
    'codelab': {
      ...(codelabClientExtensionsMeta['codelab']! as Map<String, Object?>),
      if (showBackgroundOutput)
        'background': {'version': _supportedExtensionVersion},
      if (terminal) 'terminalEvents': {'version': _supportedExtensionVersion},
    },
  };
}

/// Расширения CodeLab, согласованные при `initialize`.
///
/// Почему: блок `agentCapabilities._meta.codelab` — необязательные данные
/// агента, поэтому разбор терпим: отсутствие блока, неизвестные ключи,
/// нецелая или чужая `version`, неверная форма значения не ломают
/// `initialize` и означают «расширение не согласовано».
///
/// Для чего: приложение узнаёт, какие расширения объявил агент. Данные
/// `_meta.codelab.task` и `_meta.codelab.subagent` приложение принимает и без
/// объявления — показ не зависит от того, кто и как загрузил сессию.
///
/// Как использовать: `ready.codelabExtensions`, где `ready` —
/// `ClientConnectionReady`.
final class CodelabExtensions {
  const CodelabExtensions({
    this.tasks = false,
    this.subagents = false,
    this.subagentToolCalls = false,
    this.usage = false,
    this.usageLedger = false,
    this.sessionActions = false,
    this.background = false,
    this.terminalEvents = false,
    this.subagentsMaxDepth,
  });

  /// Разбор [meta] из `agentCapabilities._meta`.
  factory CodelabExtensions.parse(Map<String, Object?>? meta) {
    final codelab = meta?['codelab'];
    if (codelab is! Map) {
      return const CodelabExtensions();
    }
    Map<Object?, Object?>? known(String key) {
      final value = codelab[key];
      // Версия строго `int` (`1.0` и строка не принимаются). Оговорка: пакет
      // web-безопасный, а в dart2js `1.0 is int` истинно (числа — JS number),
      // поэтому на web «версия не целое 1» (`1.0`) неотличима от `1`.
      return value is Map &&
              switch (value['version']) {
                final int v => v == _supportedExtensionVersion,
                _ => false,
              }
          ? value
          : null;
    }

    final subagents = known('subagents');
    final maxDepth = subagents?['maxDepth'];
    return CodelabExtensions(
      tasks: known('tasks') != null,
      subagents: subagents != null,
      subagentToolCalls: known('subagentToolCalls') != null,
      usage: known('usage') != null,
      usageLedger: known('usageLedger') != null,
      sessionActions: known('sessionActions') != null,
      background: known('background') != null,
      terminalEvents: known('terminalEvents') != null,
      subagentsMaxDepth: maxDepth is int && maxDepth > 0 ? maxDepth : null,
    );
  }

  final bool tasks;
  final bool subagents;
  final bool subagentToolCalls;

  /// Агент объявил `usage: {"version": 1}` и шлёт `_codelab/session/usage`
  /// (D3). Та же оговорка про `1.0` на web, что и у остальных ключей.
  final bool usage;

  /// Агент объявил `usageLedger: {"version": 1}` и отвечает на
  /// `_codelab/session/usage/ledger` (change `add-usage-ledger`, D7, D9).
  /// Клиент ключ НЕ объявляет: запрос шлёт он сам.
  final bool usageLedger;

  /// Агент подтвердил `sessionActions: {"version": 1}` (change
  /// `add-session-management-actions`, D3): доступны `_codelab/session/rename`,
  /// `archive`, `delete`, а `archived` приходит от агента. Одно согласование
  /// на весь набор; клиент ключ объявляет сам.
  final bool sessionActions;

  /// Агент подтвердил `background: {"version": 1}` (change
  /// `stream-background-job-output`, D14): он шлёт `_codelab/background/*` и
  /// `_meta.codelab.background` и принимает `_codelab/background/kill`.
  /// Само по себе согласие агента ничего не включает: клиент объявляет ключ
  /// только по флагу хоста (`showBackgroundOutput`), и приложение требует
  /// обеих сторон. Та же оговорка про `1.0` на web, что и у остальных ключей.
  final bool background;

  /// Агент подтвердил `terminalEvents: {"version": 1}` (change
  /// `stream-background-job-output`, D4): клиент по запросу агента шлёт
  /// `_codelab/terminal/output|exit`. Клиент объявляет ключ сам, только при
  /// `terminal: true`; та же оговорка про `1.0` на web, что и у остальных.
  final bool terminalEvents;

  /// `subagents.maxDepth`; `null` — не объявлено или неверной формы.
  final int? subagentsMaxDepth;
}

/// Согласованные расширения соединения (`agentCapabilities._meta.codelab`).
extension ClientConnectionReadyCodelab on ClientConnectionReady {
  CodelabExtensions get codelabExtensions =>
      CodelabExtensions.parse(capabilities.meta);
}
