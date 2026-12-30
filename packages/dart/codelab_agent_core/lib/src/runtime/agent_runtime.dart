import 'dart:async';

import 'package:collection/collection.dart' show ListEquality;
import 'package:meta/meta.dart' show visibleForTesting;

import '../agents/agent_definition.dart';
import '../cancel/cancel_token.dart';
import '../config/config_load_result.dart';
import '../config/core_config.dart';
import '../config/host_settings.dart';
import '../config/key_path.dart' show isAbsolutePath;
import '../llm/model_catalog.dart';
import '../llm/model_ref.dart';
import '../llm/stream_function.dart';
import '../loop/agent_events.dart';
import '../mcp/mcp_server_config.dart';
import '../mcp/mcp_status_port.dart';
import '../permissions/modes.dart';
import '../subagents/subagent_model.dart';
import '../session/ids.dart';
import '../session/projections.dart';
import '../session/records.dart';
import '../session/session_store.dart';
import '../session/session_writer.dart';
import '../session/summary.dart';
import '../session/tree.dart';
import '../tools/registry.dart';
import '../util/logger.dart';
import '../host/host_profile.dart';
import '../host/services.dart';
import 'agent_session.dart';
import 'config_reload.dart';
import 'config_reloader.dart';
import 'core_agent_info.dart';
import 'root_session.dart';
import 'root_session_builder.dart';
import 'select_session_model.dart';
import 'session_actions.dart';
import 'session_config_resolver.dart';
import 'session_options.dart';

/// Хост запретил загрузку или изменение сессии [id] по папке из заголовка журнала.
///
/// Путь к папке в исключение не попадает (add-agent-remote-exec, D2).
final class SessionCwdNotAdmitted implements Exception {
  const SessionCwdNotAdmitted(this.id);

  final SessionId id;

  @override
  String toString() => 'SessionCwdNotAdmitted: ${id.value}';
}

/// Среда выполнения ядра (`agent-core-architecture` §5.6): создаёт,
/// открывает и перечисляет сессии этого процесса.
///
/// Почему отдельный объект: сессии делят сервисы хоста (хранилище журнала,
/// часы, id, модель), а хост и ACP-адаптер получают их через одну точку —
/// `buildAgentCore` (HOST-6).
///
/// Как использовать: [createSession] — новая сессия с журналом;
/// [loadSession] — продолжение сохранённой; [listSessions] — страница
/// сводок из хранилища; [dispose] — при выходе хоста (design.md change
/// `add-agent-core-sessions-and-compaction`, D4, D5).
abstract interface class AgentRuntime {
  Future<AgentSession> createSession(SessionSpec spec);

  /// Каталог моделей сборки: опция `model` и `AgentSession.setModel`
  /// (§2.12.2, §13.6).
  ModelCatalog get models;

  /// Открывает журнал, дописывает синтетические результаты прерванных
  /// вызовов и восстанавливает транскрипт, режим, план и усилие
  /// рассуждения. [model] — модель сессии; `null` — последняя
  /// `model_change` ветки, найденная в [models], иначе модель по умолчанию
  /// конфигурации с логом `session.model.not_restored` (design.md change
  /// `add-dart-agent-acp-server`, D3). [cwd] — рабочая папка клиента: если
  /// она не совпадает с заголовком, сессия работает в ней и пишет `custom`
  /// `codelab.cwd_changed` (§13.5, шаг 2).
  ///
  /// Если задана [admitJournalCwd], до открытия и ремонта журнала хост
  /// проверяет папку из заголовка независимо от переданной [cwd]. При
  /// отказе бросает [SessionCwdNotAdmitted] до сборки сессии и записи в журнал.
  ///
  /// [mcpServers] — серверы MCP, которые клиент прислал в `session/load`
  /// (`origin: session`); описания серверов в журнал не пишутся, поэтому
  /// клиент присылает их заново (§13.5; design.md change
  /// `add-agent-mcp-client`, D6).
  Future<AgentSession> loadSession(
    SessionId id,
    SessionHostPorts ports, {
    ModelRef? model,
    String? cwd,
    Future<bool> Function(String journalCwd)? admitJournalCwd,
    List<McpServerConfig> mcpServers = const [],
  });

  /// Страница сводок хранилища; неверный курсор — `InvalidCursor`.
  Future<SessionPage> listSessions({
    String? cwd,
    String? cursor,
    int pageSize = 50,
  });

  /// Перезагружает конфигурацию из [AgentCoreServices.config] и применяет
  /// её к работающему агенту (design.md change
  /// `add-config-writer-and-reload`, D8; CFG-15, CFG-16).
  ///
  /// Почему на рантайме: снимок, функция модели и каталог заменяются одной
  /// атомарной операцией, а живые сессии получают `ModelOptionsChanged`.
  /// Вызывают сигнал `ConfigSource.changes` (рантайм подписан сам),
  /// `/config reload` и `/mcp reload`. Не бросает: ошибка загрузки или
  /// повторной проверки — итог `failed` с прежним снимком. Перезагрузка,
  /// начатая во время идущей, ставит не больше одного повтора, и все такие
  /// вызовы получают его итог. После `dispose()` результат отбрасывается
  /// (итог `unchanged`, снимок не меняется). Без источника — [StateError].
  Future<ConfigApplyReport> reloadConfig();

  /// Загружает конфигурацию без применения (`/config check`): по доверию,
  /// закреплённому в `ConfigSource.initial`. Отложенные до перезапуска ключи
  /// (новое `trusted_projects` и др.) приходят предупреждениями результата с
  /// событием `config.reload.restart_required` и ключом в `key` — команда
  /// печатает их строкой `Restart required`. Состояние рантайма не меняется.
  /// Исключение загрузки уходит вызывающему. Без источника — [StateError].
  Future<ConfigLoadResult> checkConfig();

  /// Состояние конфигурации на момент вызова; без источника — снимок
  /// сборки без источников.
  ConfigStatus configStatus();

  /// Порт состояния MCP-серверов открытой сессии [id] для хоста (design.md
  /// change `add-provider-setup-ui`, D12, решение Q18): снимок `servers`,
  /// поток `changes` и `reconnect(name)`.
  ///
  /// Порт есть у любой открытой сессии: без серверов `servers` пуст, а
  /// `changes` пришлёт список, когда серверы появятся после перезагрузки
  /// конфига (рантайм переподписывается на новый `McpSessionTools` сам).
  /// `null` — сессия неизвестна или закрыта. Поток закрывается вместе с
  /// сессией и с `dispose()`.
  McpStatusPort? mcpStatus(SessionId id);

  /// Задаёт пользовательский заголовок сессии [id] без её загрузки: дописывает
  /// в журнал `session_info` с `source: "user"` (agent-runtime
  /// «Переименование, архивирование и удаление сессии по id»; design.md change
  /// `add-session-management-actions`, D1, D14; SESM-6).
  ///
  /// Почему на рантайме, а не слэш-командой: действие из сайдбара идёт над
  /// любой сессией по id и не должно поднимать ход, занимать его слот или
  /// грузить транскрипт. Допустимо во время идущего хода: запись встаёт в
  /// очередь журнала (SES-4, SES-16). У сессии, открытой в процессе, запись
  /// идёт через её писателя, и она эмитит `SessionTitleChanged`.
  ///
  /// Как использовать: [cwd] — абсолютный путь ядра (ACP-адаптер переводит
  /// путь хоста через `HostPaths`), [title] нормализуется как автоматический
  /// (пробелы схлопнуты, до 80 символов). Отказы: [InvalidSessionId],
  /// [InvalidSessionCwd], [EmptySessionTitle] — до обращения к хранилищу;
  /// нет сессии — `SessionNotFound`. Это не инструмент модели.
  /// При заданном [admitJournalCwd] хост проверяет исходную папку журнала
  /// перед каждым действием по id, в том числе над открытой сессией.
  /// Отказ — [SessionCwdNotAdmitted] без изменения сессии и журнала.
  Future<void> renameSession(
    String cwd,
    SessionId id,
    String title, {
    Future<bool> Function(String journalCwd)? admitJournalCwd,
  });

  /// Ставит или снимает признак архива сессии [id] без её загрузки: дописывает
  /// `custom codelab.archived` (agent-sessions «Признак архива сессии»,
  /// latest-wins; D4).
  ///
  /// Для чего: архив — свойство сессии на агенте, его видят все клиенты
  /// (`SessionSummary.archived`). Идемпотентно по значению, допустимо во
  /// время хода, у открытой сессии эмитит `SessionArchivedChanged`. Отказы и
  /// предусловия — как у [renameSession]. Не инструмент модели.
  Future<void> archiveSession(
    String cwd,
    SessionId id,
    bool archived, {
    Future<bool> Function(String journalCwd)? admitJournalCwd,
  });

  /// Необратимо удаляет сессию [id] и весь её след (`SessionStore.delete`,
  /// DEL-1) без её загрузки.
  ///
  /// Если сессия открыта и в ней идёт ход или она ещё открывается —
  /// [SessionBusy], файлы не тронуты (DEL-2). Открытая простаивающая сессия
  /// сперва закрывается и снимается с реестра, и только потом стираются
  /// файлы: живой писатель иначе воссоздал бы журнал. Неизвестный id — без
  /// ошибки. Отказы ввода — как у [renameSession]. Не инструмент модели:
  /// модель не должна уметь стереть журнал (D2).
  Future<void> deleteSession(
    String cwd,
    SessionId id, {
    Future<bool> Function(String journalCwd)? admitJournalCwd,
  });

  /// Возможность субагентов по применённому конфигу: `null` — в нём
  /// `subagents.enabled: false`, иначе значение с `maxDepth`
  /// (`subagents.max_depth`). Читается из применённого снимка при каждом
  /// обращении, поэтому живая перезагрузка действует без перезапуска;
  /// адаптер строит по нему объявление в `initialize` (design.md change
  /// `add-subagents-and-tasks`, D37). Сессия получает `agent` по конфигу
  /// на момент своего создания.
  SubagentsInfo? get subagents;

  /// Отменяет идущие ходы, дожидается записи журналов и закрывает потоки
  /// событий. Ждёт и сессии, закрытие которых уже идёт (удаление).
  ///
  /// Сбой закрытия одной сессии не мешает закрыть остальные: первая ошибка
  /// бросается в конце.
  Future<void> dispose();
}

/// Реализация среды выполнения; создаётся только `buildAgentCore` (HOST-6).
final class AgentRuntimeImpl implements AgentRuntime {
  AgentRuntimeImpl({
    required this.profile,
    required this.services,
    required CoreConfig config,
    required this.registry,
    required StreamFunction stream,
    this.modelsFor,
    this.configCommand = true,
  }) {
    _reloader = ConfigReloader(
      services: services,
      modelsFor: modelsFor,
      initial: AppliedConfig(
        config: config,
        stream: stream,
        catalog: services.models ?? FixedModelCatalog([config.defaultModel]),
        values: services.config?.initial.values ?? const {},
        host: services.config?.initial.host,
        loadedAt: services.clock.now(),
        sources: services.config?.initial.sources ?? const [],
      ),
      onReplaced: _applyToSessions,
    );
  }

  final HostProfile profile;
  final AgentCoreServices services;
  final ToolRegistry registry;

  /// Функция хоста: функция модели и каталог по `CoreConfig` применённого
  /// снимка (D8). `null` — перезагрузки нет. При сборке не вызывается.
  final ConfiguredModels Function(CoreConfig config)? modelsFor;

  /// Объявлять ли встроенную команду `/config` (`false` у `serve --ws`, R0-3).
  /// Потребитель — встроенные команды (задача 7.2); рантайм только хранит
  /// флаг, чтобы сессии объявили команды по нему и по `services.config`.
  final bool configCommand;

  /// Применённый снимок. Шаг, ход или проверка читают его один раз: между
  /// двумя чтениями перезагрузка могла его заменить (D8, «Двойной снимок
  /// невозможен»).
  AppliedConfig get _applied => _reloader.applied;

  /// Перезагрузка конфигурации; владелец применённого снимка.
  late final ConfigReloader _reloader;

  /// Применённый `CoreConfig` (шов тестов и `forSessionCwd` сессий).
  @visibleForTesting
  CoreConfig get config => _applied.config;

  /// `values` применённого снимка: прежние значения отложенных листьев
  /// (D8, шаг 5). Шов тестов.
  @visibleForTesting
  Map<String, Object?> get appliedValues => _applied.values;

  /// Прежние `HostSettings`: ключи хоста `restartRequired` и до перезапуска не
  /// меняются. Шов тестов; `null` без источника.
  @visibleForTesting
  HostSettings? get appliedHost => _applied.host;

  /// Функция модели применённого снимка.
  StreamFunction get stream => _applied.stream;

  @override
  ModelCatalog get models => _applied.catalog;
  final _sessions = <RootSession>[];

  /// Идущие закрытия сессий, уже убранных из [_sessions] ([_detach]).
  final _detached = <Future<void>>{};

  var _disposed = false;

  /// Конфигурация открываемых сессий: снимок корня или своя у другой папки.
  late final _sessionConfigs = SessionConfigResolver(
    services: services,
    modelsFor: modelsFor,
    shutdown: _shutdown.token,
    isDisposed: () => _disposed,
  );

  /// Сборка сессий из частей; готовая сразу попадает в [_sessions].
  late final _builder = RootSessionBuilder(
    services: services,
    profile: profile,
    registry: registry,
    reloader: _reloader,
    configCommand: configCommand,
    shutdown: _shutdown.token,
    isDisposed: () => _disposed,
    register: _sessions.add,
  );

  /// Отменяется в [dispose]: подключение MCP-серверов не должно пережить
  /// рантайм (`McpConnectRequest.cancel`).
  final _shutdown = CancelTokenSource();

  SessionStore get _store => services.sessions;

  @override
  Future<AgentSession> createSession(SessionSpec spec) async {
    // Снимок начала: сессия, создаваемая во время замены, получает его
    // целиком (D8, «Создание сессии»).
    final start = _applied;
    // Id и время фиксируются до конфигурации папки: журнал создаётся только
    // после неё (D21, «Журнал — после конфигурации»), а id нужен логам шагов.
    final sessionId = newSessionId(services.clock, services.ids);
    final createdAt = services.clock.now();
    final sessionLogger = spec.ports.logger ?? services.logger;
    final scope = await _sessionConfigs.resolve(
      start,
      id: sessionId,
      cwd: spec.cwd,
      logger: sessionLogger,
    );
    final settings = scope.settings;
    final header = SessionHeader(
      id: sessionId,
      cwd: spec.cwd,
      created: createdAt,
      agent: coreAgentInfo,
      metadata: {'profile': profile.name},
    );
    await _store.create(header);
    final model = spec.model != null
        ? _resolve(scope.applied, spec.model!, settings.effort)
        : await _selectModel(scope.applied, settings, header.id, sessionLogger);
    final session = await _builder.build(
      snapshot: SessionSnapshot.empty(header),
      cwd: spec.cwd,
      settings: settings,
      mode: spec.mode ?? settings.permissions.mode ?? profile.defaultMode,
      model: model,
      effort: settings.effort,
      ports: spec.ports,
      extraBeforeToolCall: [
        ...spec.extraBeforeToolCall,
        ...spec.ports.extraBeforeToolCall,
      ],
      extraAfterToolCall: [
        ...spec.extraAfterToolCall,
        ...spec.ports.extraAfterToolCall,
      ],
      mcpServers: spec.mcpServers,
      scope: scope,
    );
    try {
      await session.writer.append(
        (id, parent, at) => modelChangeRecord(id, parent, at, model),
      );
    } on Object {
      await _abandon(session);
      rethrow;
    }
    // Явная модель вызывающего — выбор пользователя: запоминается после
    // записи в журнал (D6). Автоматический выбор память не трогает.
    if (spec.model != null) {
      await rememberLastModel(
        services.lastModel,
        model,
        sessionLogger,
        header.id,
      );
    }
    // «Живая» для перезагрузки — возвращённая вызывающему (ACP-8: до ответа
    // `session/new` уведомлений нет).
    session.handedOut = true;
    return session;
  }

  /// Модель новой сессии без `spec.model` (D5): цепочка «явная → последняя →
  /// первый провайдер» через [selectSessionModel]; порт читается только когда
  /// модель конфига неявная. Сбой чтения не ломает сессию: событие
  /// `model.last_used.ignored {reason: <runtimeType>}` (без текста ошибки, в
  /// нём могут быть пути), шаг 3. Итог пишется событием
  /// `session.model.selected` с источником (§16).
  Future<ModelRef> _selectModel(
    AppliedConfig start,
    CoreConfig settings,
    SessionId sessionId,
    Logger logger,
  ) async {
    ModelId? last;
    final port = services.lastModel;
    if (port != null &&
        settings.defaultModelSource != DefaultModelSource.config) {
      try {
        last = await port.read();
      } on Object catch (error) {
        logger.log(
          LogLevel.warning,
          'model.last_used.ignored',
          fields: {
            'session_id': sessionId.value,
            'reason': error.runtimeType.toString(),
          },
        );
      }
    }
    final (picked, source) = selectSessionModel(
      settings,
      last,
      start.catalog,
      effort: settings.effort,
    );
    final model = _resolve(start, picked, settings.effort);
    if (last != null && source != DefaultModelSource.lastUsed) {
      // Память есть, но модели в каталоге сессии нет (провайдер удалён или
      // сессия вне корня запуска): причину видно в логе, содержимого файла
      // состояния в записи нет (§16).
      logger.log(
        LogLevel.info,
        'model.last_used.ignored',
        fields: {'session_id': sessionId.value, 'reason': 'not in catalog'},
      );
    }
    logger.log(
      LogLevel.info,
      'session.model.selected',
      fields: {
        'session_id': sessionId.value,
        'model': '${model.provider}/${model.id}',
        'source': source.wireName,
      },
    );
    return model;
  }

  /// Сессия не вернулась вызывающему: серверы MCP, подключённые при сборке,
  /// закрываются, иначе их процессы пережили бы неудавшийся `session/new`.
  Future<void> _abandon(RootSession session) => _detach(session, () async {
    try {
      await session.mcp.close();
    } on Object catch (error, stack) {
      session.logger.log(
        LogLevel.warning,
        'mcp.server.failed',
        fields: {
          'session_id': session.id.value,
          'reason': 'closing MCP servers failed: ${error.runtimeType}',
        },
        error: error.runtimeType,
        stack: stack,
      );
    }
  });

  /// Убирает [session] из списка и ждёт её закрытия [close].
  ///
  /// Почему не просто удаление из списка: [dispose] обходит список и не узнал
  /// бы о закрытии, начатом до него, а хост после `dispose()` может сразу
  /// завершить процесс и оставить MCP-серверы сессии без владельца.
  Future<void> _detach(
    RootSession session,
    Future<void> Function() close,
  ) async {
    _sessions.remove(session);
    final closing = close();
    _detached.add(closing);
    try {
      await closing;
    } finally {
      _detached.remove(closing);
    }
  }

  /// Загрузка идёт в той же цепочке по id, что `renameSession`,
  /// `archiveSession` и `deleteSession` (design.md change
  /// `add-session-management-actions`, D5).
  ///
  /// Почему: между `SessionStore.open` и добавлением сессии в реестр она
  /// невидима для операций по id. Удаление в этом окне ничего бы не закрыло и
  /// стёрло файлы под открывающейся сессией (DEL-2), а запись по id взяла бы
  /// лист журнала, который загрузка тут же продолжит, и раздвоила бы дерево.
  /// В цепочке операция по id видит либо ещё не начатую загрузку, либо уже
  /// отданную сессию.
  @override
  Future<AgentSession> loadSession(
    SessionId id,
    SessionHostPorts ports, {
    ModelRef? model,
    String? cwd,
    Future<bool> Function(String journalCwd)? admitJournalCwd,
    List<McpServerConfig> mcpServers = const [],
  }) => _serialById(
    id,
    () => _loadSessionNow(
      id,
      ports,
      model: model,
      cwd: cwd,
      admitJournalCwd: admitJournalCwd,
      mcpServers: mcpServers,
    ),
  );

  Future<AgentSession> _loadSessionNow(
    SessionId id,
    SessionHostPorts ports, {
    ModelRef? model,
    String? cwd,
    Future<bool> Function(String journalCwd)? admitJournalCwd,
    List<McpServerConfig> mcpServers = const [],
  }) async {
    final start = _applied;
    // D13.8, «Гонка `close()` и `loadSession`»: закрывающаяся сессия того же
    // id считается открытой, пока `close()` не завершён, — журнал читается
    // после её итоговых записей, и задачи закрываемой сессии не принимаются
    // за сирот. Отдельного срока нет (Q16): сроки задаёт сам `close()`.
    for (final closing in [
      for (final s in _sessions)
        if (s.id == id && s.closing != null) s.closing!,
    ]) {
      try {
        await closing;
      } on Object {
        // Ошибка закрытия — дело вызвавшего `close()`; для нас важен конец.
      }
    }
    // D13.8, «Гонка `close()` и `loadSession`»: ответ «в рантайме открыта
    // другая сессия с тем же id» фиксируется СИНХРОННО сразу после ожидания и
    // до чтения журнала — он описывает состояние не позже снимка. Ленивое
    // вычисление после `_store.open` принимало задачи сессии, закрытой между
    // чтением и проверкой, за сирот. Закрытая сессия (`closeDone`) открытой
    // не считается: её итог уже в журнале; начавшая закрываться после
    // ожидания остаётся живым владельцем (безопасная сторона). Открываемой
    // сессии в `_sessions` ещё нет, поэтому `identical` не нужен.
    final ownerSessionOpen = _sessions.any((s) => s.id == id && !s.closeDone);
    final admitted = admitJournalCwd == null
        ? null
        : await _admitHeader(id, admitJournalCwd);
    final snapshot = await _openAdmitted(id, admitted);
    final restored = buildLlmContext(snapshot);
    final scope = await _sessionConfigs.resolve(
      start,
      id: id,
      cwd: cwd ?? snapshot.header.cwd,
      logger: ports.logger ?? services.logger,
    );
    final settings = scope.settings;
    final effort =
        ReasoningEffort.values
            .where((e) => e.name == restored.config['effort'])
            .firstOrNull ??
        settings.effort;
    // Модель журнала выигрывает, если её знает каталог (D3); иначе —
    // поведение этапа 3: модель конфигурации и новая model_change.
    final journalModel = switch (restored.model) {
      final ModelChangeRecord record => scope.applied.catalog.resolve(
        ModelId('${record.provider}/${record.modelId}'),
        effort: effort,
      ),
      null => null,
    };
    final chosen = model != null
        ? _resolve(scope.applied, model, effort)
        : journalModel ??
              _resolve(scope.applied, settings.defaultModel, effort);
    final header = snapshot.header.cwd;
    final session = await _builder.build(
      snapshot: snapshot,
      cwd: cwd ?? header,
      settings: settings,
      mode:
          ModeId.values.where((m) => m.value == restored.modeId).firstOrNull ??
          settings.permissions.mode ??
          profile.defaultMode,
      model: chosen,
      effort: effort,
      ports: ports,
      extraBeforeToolCall: ports.extraBeforeToolCall,
      extraAfterToolCall: ports.extraAfterToolCall,
      mcpServers: mcpServers,
      scope: scope,
    );
    try {
      final recovery = session.recovery();
      await recovery.heal();
      // Задачи, оставшиеся `running` после сбоя, — до выдачи сессии, а не
      // лениво на первом `prompt()` (D13.5).
      await recovery.recoverJobs(ownerSessionOpen: ownerSessionOpen);
      if (restored.model case final journal?
          when journal.provider != chosen.provider ||
              journal.modelId != chosen.id) {
        session.logger.log(
          LogLevel.warning,
          'session.model.not_restored',
          fields: {
            'session_id': id.value,
            'journal': '${journal.provider}/${journal.modelId}',
            'model': '${chosen.provider}/${chosen.id}',
          },
        );
        await session.writer.append(
          (id, parent, at) => modelChangeRecord(id, parent, at, chosen),
        );
      }
      // Явная модель вызывающего запоминается после `model_change` (как у
      // `setModel`, D6); восстановленная из журнала и модель конфигурации —
      // нет.
      if (model != null) {
        await rememberLastModel(services.lastModel, chosen, session.logger, id);
      }
      final history = await session.restoreHistory();
      final base = _agentBaseOf(snapshot, scope.applied.catalog);
      await session.options.restoreAgent(
        restored.config['agent'],
        modeRecorded: base.modeRecorded,
        baseMode: base.mode ?? settings.permissions.mode ?? profile.defaultMode,
        baseModel:
            base.model ??
            _resolve(scope.applied, settings.defaultModel, effort),
      );
      // Якорь сжатия — после `restoreAgent`: промпт и схемы агента журнала
      // известны только теперь, а `raw` обязан считаться по ним (D5).
      session.compaction.adoptLoaded(history);
      if (cwd != null && cwd != header) {
        await session.writer.append(
          (id, parent, at) => CustomRecord(
            id: id,
            parentId: parent,
            timestamp: at,
            customType: 'codelab.cwd_changed',
            data: {'from': header, 'to': cwd},
          ),
        );
      }
    } on Object {
      await _abandon(session);
      rethrow;
    }
    session.handedOut = true;
    return session;
  }

  /// База агента из журнала: режим и модель до записи, которая перевела
  /// сессию из `default` в агента (D11). Поля `null` — записей не было, и
  /// вызывающий берёт значения конфигурации сессии. `modeRecorded` — после
  /// последней записи о выборе агента есть `mode_change` (design.md change
  /// `persist-mode-after-journal-failure`, D4).
  ({ModeId? mode, ModelRef? model, bool modeRecorded}) _agentBaseOf(
    SessionSnapshot snapshot,
    ModelCatalog catalog,
  ) {
    ModeId? mode;
    ModelRef? model;
    ({ModeId? mode, ModelRef? model}) base = (mode: null, model: null);
    String current = defaultAgentName;
    var modeRecorded = false;
    for (final record in pathToLeaf(snapshot)) {
      switch (record) {
        case ModeChangeRecord(:final modeId):
          mode = ModeId.values.where((m) => m.value == modeId).firstOrNull;
          modeRecorded = true;
        case ModelChangeRecord(:final provider, modelId: final id):
          model = catalog.resolve(ModelId('$provider/$id'));
        case ConfigChangeRecord(optionId: 'agent', :final value):
          if (current == defaultAgentName && value != defaultAgentName) {
            base = (mode: mode, model: model);
          }
          current = value;
          modeRecorded = false;
        default:
          break;
      }
    }
    return (mode: base.mode, model: base.model, modeRecorded: modeRecorded);
  }

  /// Ссылка каталога с уровнем рассуждения сессии; модели нет в каталоге —
  /// ссылка как есть, но тоже с уровнем только при рассуждении (§2.12.3).
  ModelRef _resolve(
    AppliedConfig from,
    ModelRef model,
    ReasoningEffort effort,
  ) =>
      from.catalog.resolve(
        ModelId('${model.provider}/${model.id}'),
        effort: effort,
      ) ??
      modelWithEffort(model, model.supportsReasoning ? effort : null);

  @override
  Future<SessionPage> listSessions({
    String? cwd,
    String? cursor,
    int pageSize = 50,
  }) => _store.list(cwd: cwd, cursor: cursor, pageSize: pageSize);

  // ---- операции над сессией по id (design.md change
  // `add-session-management-actions`, D1, D4, D5, D14) ----------------------

  /// Хвост цепочки операций по id: две операции над одной не открытой сессией
  /// читают лист журнала одна за другой, иначе обе взяли бы один `parentId` и
  /// вторая запись ушла бы на боковую ветку (SES-16 для сессий без писателя).
  final _byIdTails = <SessionId, Future<void>>{};

  Future<T> _serialById<T>(SessionId id, Future<T> Function() operation) {
    final previous = _byIdTails[id] ?? Future<void>.value();
    final run = previous.then((_) => operation());
    final tail = run.then<void>((_) {}, onError: (Object _) {});
    _byIdTails[id] = tail;
    unawaited(
      tail.then((_) {
        if (identical(_byIdTails[id], tail)) {
          _byIdTails.remove(id);
        }
      }),
    );
    return run;
  }

  /// Ввод операции по id до хранилища: ULID и абсолютный путь ядра (DEL-3).
  void _checkTarget(String cwd, SessionId id) {
    if (!isSessionIdFormat(id.value)) {
      throw const InvalidSessionId();
    }
    if (!isAbsolutePath(cwd)) {
      throw const InvalidSessionCwd();
    }
  }

  /// Открытая в процессе сессия [id] (не закрытая и отданная вызывающему);
  /// `null` — сессии в памяти нет.
  RootSession? _openById(SessionId id) {
    for (final session in _sessions) {
      if (session.id == id && session.handedOut && !session.isClosed) {
        return session;
      }
    }
    return null;
  }

  /// Только внутри очереди по id. Обычный open может чинить журнал,
  /// поэтому до разрешения хоста читаем строго исходную первую строку.
  Future<SessionHeader> _admitHeader(
    SessionId id,
    Future<bool> Function(String) admit,
  ) async {
    final header = await _store.readHeader(id);
    if (header.id != id || !await admit(header.cwd)) {
      throw SessionCwdNotAdmitted(id);
    }
    return header;
  }

  /// Не использовать снимок другой папки, если в ходе проверки хостом
  /// заголовок заменили вне очереди рантайма.
  Future<SessionSnapshot> _openAdmitted(
    SessionId id,
    SessionHeader? admitted,
  ) async {
    final snapshot = await _store.open(id);
    if (admitted != null &&
        (snapshot.header.id != id ||
            snapshot.header.cwd != admitted.cwd ||
            snapshot.repair.headerMissing)) {
      throw SessionCwdNotAdmitted(id);
    }
    return snapshot;
  }

  /// Дописывает запись в журнал не открытой сессии: снимок читается, лист —
  /// родитель, запись уходит `append`, дескриптор закрывается. Ошибка
  /// хранилища (в том числе `SessionNotFound`) уходит вызывающему.
  Future<R> _appendDetached<R extends SessionRecord>(
    SessionId id,
    SessionHeader? admitted,
    RecordBuilder<R> build,
  ) async {
    final snapshot = await _openAdmitted(id, admitted);
    final record = build(
      newRecordId(services.ids, snapshot.byId.containsKey),
      snapshot.leafId,
      services.clock.now(),
    );
    try {
      await _store.append(id, record, durable: true);
    } finally {
      await _store.close(id);
    }
    return record;
  }

  @override
  Future<void> renameSession(
    String cwd,
    SessionId id,
    String title, {
    Future<bool> Function(String journalCwd)? admitJournalCwd,
  }) async {
    _checkTarget(cwd, id);
    final normalized = sessionTitleFrom(title);
    if (normalized == null) {
      throw const EmptySessionTitle();
    }
    await _serialById(id, () async {
      final admitted = admitJournalCwd == null
          ? null
          : await _admitHeader(id, admitJournalCwd);
      if (_openById(id) case final open?) {
        await open.renameByUser(normalized);
        return;
      }
      await _appendDetached(
        id,
        admitted,
        (rid, parent, at) => SessionInfoRecord(
          id: rid,
          parentId: parent,
          timestamp: at,
          title: normalized,
          source: TitleSource.user.name,
        ),
      );
      // Текст заголовка — пользовательские данные, в лог не идёт (§16).
      services.logger.log(
        LogLevel.info,
        'session.rename',
        fields: {'session_id': id.value, 'source': TitleSource.user.name},
      );
    });
  }

  @override
  Future<void> archiveSession(
    String cwd,
    SessionId id,
    bool archived, {
    Future<bool> Function(String journalCwd)? admitJournalCwd,
  }) async {
    _checkTarget(cwd, id);
    await _serialById(id, () async {
      final admitted = admitJournalCwd == null
          ? null
          : await _admitHeader(id, admitJournalCwd);
      if (_openById(id) case final open?) {
        await open.archive(archived);
        return;
      }
      await _appendDetached(
        id,
        admitted,
        (rid, parent, at) => archivedRecord(rid, parent, at, archived),
      );
      services.logger.log(
        LogLevel.info,
        'session.archive',
        fields: {'session_id': id.value, 'archived': archived},
      );
    });
  }

  @override
  Future<void> deleteSession(
    String cwd,
    SessionId id, {
    Future<bool> Function(String journalCwd)? admitJournalCwd,
  }) async {
    _checkTarget(cwd, id);
    await _serialById(id, () async {
      if (admitJournalCwd != null) {
        try {
          await _admitHeader(id, admitJournalCwd);
        } on SessionNotFound {
          // Повторный delete успешен без удаления остатков на диске.
          // Если сессия жива, успех снял бы её мост без допуска.
          if (_sessions.any((s) => s.id == id && !s.isClosed)) rethrow;
          return;
        }
      }
      final inMemory = [
        for (final session in _sessions)
          if (session.id == id) session,
      ];
      // Открывающаяся сессия (ещё не отдана вызывающему) занята так же, как
      // идущий ход: её журнал вот-вот будет писаться.
      if (inMemory.any((s) => !s.isClosed && (!s.handedOut || s.isBusy))) {
        services.logger.log(
          LogLevel.warning,
          'session.delete.refused',
          fields: {'session_id': id.value, 'reason': 'sessionBusy'},
        );
        throw SessionBusy(id);
      }
      // Сначала закрыть и снять с реестра, потом стирать файлы: живой писатель
      // воссоздал бы журнал следующей записью (DEL-2).
      for (final session in inMemory) {
        await _detach(session, session.close);
      }
      await _store.delete(id);
      services.logger.log(
        LogLevel.info,
        'session.delete',
        fields: {'session_id': id.value},
      );
    });
  }

  @override
  Future<void> dispose() async {
    // Сначала отказ от сигналов и отбрасывание идущей перезагрузки: её
    // результат после `dispose()` не применяется (D8, шаг 2).
    _disposed = true;
    (Object, StackTrace)? failure;
    try {
      await _reloader.dispose();
    } on Object catch (error, stack) {
      // Ошибка отписки не должна оставлять сессии и их процессы открытыми.
      failure = (error, stack);
    }
    _shutdown.cancel(const ShutdownCancel());
    // Копия: пока ждём закрытия одной сессии, `deleteSession` или неудавшееся
    // открытие убирают из списка другую, и обход самого списка оборвался бы,
    // оставив остальные сессии и их MCP-серверы открытыми.
    for (final session in [..._sessions]) {
      try {
        await session.close();
      } on Object catch (error, stack) {
        // Сбой одной сессии не оставляет открытыми остальные; хост получает
        // первую ошибку в конце. Текст ошибки может нести путь, в лог идёт
        // только её класс (§16).
        session.logger.log(
          LogLevel.warning,
          'session.close.failed',
          fields: {
            'session_id': session.id.value,
            'error_class': error.runtimeType.toString(),
          },
        );
        failure ??= (error, stack);
      }
    }
    _sessions.clear();
    // Закрытия, начатые не здесь; их ошибку получает тот, кто их начал.
    for (final closing in [..._detached]) {
      try {
        await closing;
      } on Object {
        // Для остановки важен только конец закрытия.
      }
    }
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }

  // ---- перезагрузка конфигурации (design.md change
  // `add-config-writer-and-reload`, D8, D14; CFG-15, CFG-16) -----------------

  @override
  Future<ConfigApplyReport> reloadConfig() => _reloader.reload();

  @override
  Future<ConfigLoadResult> checkConfig() => _reloader.check();

  @override
  ConfigStatus configStatus() => _reloader.status();

  /// Доводит заменённый снимок до живых сессий: модель и опции (шаг 7б), затем
  /// серверы конфига (шаг 7а), если изменился хотя бы один ключ
  /// ([keysChanged]). Возвращает начатые замены серверов: `ConfigReloader`
  /// ждёт их после замены снимка.
  List<Future<void>> _applyToSessions(
    AppliedConfig before,
    AppliedConfig after, {
    required bool keysChanged,
  }) {
    _notifySessions(before, after);
    return [
      if (keysChanged)
        for (final session in [..._sessions])
          if (session.handedOut && !session.isClosed && !session.isolated)
            session.mcpUpdates.applyConfig(),
    ];
  }

  /// Шаг 7: живые сессии — возвращённые вызывающему и не закрытые. Сессия,
  /// чья модель исчезла из каталога, закрепляется за прежней функцией модели;
  /// изменившийся список моделей даёт `ModelOptionsChanged`.
  void _notifySessions(AppliedConfig before, AppliedConfig after) {
    final listChanged = !const ListEquality<String>().equals(
      [for (final m in before.catalog.models) m.id.value],
      [for (final m in after.catalog.models) m.id.value],
    );
    for (final session in [..._sessions]) {
      // Сессия папки с портом держит снимок открытия до закрытия (D21, Q19).
      if (!session.handedOut || session.isClosed || session.isolated) {
        continue;
      }
      session.options
        ..afterCatalogReplaced(
          before: before.catalog,
          after: after.catalog,
          previousStream: before.stream,
        )
        ..afterSettingsReloaded();
      if (listChanged) {
        session.publishFromRuntime(ModelOptionsChanged(session.id));
      }
    }
  }

  @override
  SubagentsInfo? get subagents {
    final config = _applied.config.subagents;
    // Эффективная глубина — `subagents.max_depth` (D37, D45 Т9); значение
    // живое и относится к новым сессиям (D46, п. 2).
    return config.enabled ? SubagentsInfo(maxDepth: config.maxDepth) : null;
  }

  @override
  McpStatusPort? mcpStatus(SessionId id) {
    for (final session in _sessions) {
      if (session.id == id && !session.isClosed) {
        return session.mcpUpdates.status;
      }
    }
    return null;
  }
}
