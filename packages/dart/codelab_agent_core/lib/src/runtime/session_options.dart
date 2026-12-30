import 'dart:async';

import '../agents/agent_definition.dart';
import '../cancel/cancel_token.dart';
import '../compaction/estimate.dart';
import '../compaction/settings.dart';
import '../config/core_config.dart';
import '../host/last_model_store.dart';
import '../llm/event_stream.dart';
import '../llm/model_catalog.dart';
import '../llm/model_ref.dart';
import '../llm/stream_function.dart';
import '../loop/agent.dart';
import '../loop/agent_events.dart';
import '../loop/loop_config.dart';
import '../permissions/modes.dart';
import '../permissions/policy.dart';
import '../session/records.dart';
import '../session/session_writer.dart';
import '../subagents/child_tools.dart' show subagentWindowOk;
import '../tools/agent_tool.dart';
import '../tools/registry.dart';
import '../util/logger.dart';
import 'agent_session.dart';

/// Опции открытой сессии — модель, усилие, режим и агент — и порядок их смены
/// (§13.6). Решения: D11 — design.md change `add-agent-project-files`; D8 —
/// `add-config-writer-and-reload`; D6 — `add-agent-mcp-client`; D40 —
/// `add-subagents-and-tasks`.
///
/// Почему отдельно от `RootSession`: опции связаны между собой (агент задаёт
/// режим, модель и набор инструментов, модель — видимость субагентов), а
/// смена может прийти посреди хода. Согласованность держат одна очередь и одна
/// граница шага, и менять это состояние должен один владелец.
///
/// Для чего: единственное место, где меняются модель, режим политики, набор
/// схем и системный промпт [Agent]. Смена между ходами действует сразу, смена
/// во время хода — с границы шага, чтобы пакет вызовов не увидел смеси.
/// Исключение — [setMode]: режим политики меняется уже со следующего вызова
/// инструмента.
///
/// Как использовать: сессия создаёт его один раз после писателя журнала.
/// Публичные методы смены ([setModel], [setEffort], [setMode], [setAgent])
/// встают в очередь. Перед ходом сессия дожидается [work] и зовёт
/// [beginTurn], хук `prepareNextStep` — [takeStepUpdate], перезагрузка
/// конфигурации — [afterCatalogReplaced] и [afterSettingsReloaded],
/// `loadSession` — [restoreAgent]. Закрытие ждёт [settled] до закрытия журнала.
final class SessionOptions {
  /// [catalogOf], [streamOf] и [settingsOf] читаются при каждом обращении: у
  /// сессии в корне перезагрузка меняет снимок под живой сессией (D8), у сессии
  /// папки с портом это её собственная неизменная конфигурация (D21 change
  /// `require-project-folder`). [takeMcpUpdate]
  /// забирает накопленное изменение MCP-набора в [registry]; `true` — набор
  /// изменился. [publish] отдаёт событие подписчикам без записи: режим
  /// в журнал пишет сам класс.
  SessionOptions({
    required SessionId sessionId,
    required Agent agent,
    required PermissionPolicy policy,
    required ToolRegistry registry,
    required SessionWriter writer,
    required List<AgentDefinition> agents,
    required ModeId mode,
    required ModeId modeFloor,
    required ModelRef model,
    required ReasoningEffort effort,
    required bool subagentsShown,
    required ModelCatalog Function() catalogOf,
    required StreamFunction Function() streamOf,
    required CoreConfig Function() settingsOf,
    required String Function(ModeId mode, AgentDefinition? agent) compose,
    required bool Function() takeMcpUpdate,
    required bool Function() isClosed,
    required void Function(AgentEvent event) publish,
    required LastModelStore? lastModel,
    required Logger logger,
  }) : _id = sessionId,
       _agent = agent,
       _policy = policy,
       _registry = registry,
       _writer = writer,
       _agents = agents,
       _mode = mode,
       _modeFloor = modeFloor,
       _model = model,
       _effort = effort,
       _subagentsShown = subagentsShown,
       _catalogOf = catalogOf,
       _streamOf = streamOf,
       _settingsOf = settingsOf,
       _compose = compose,
       _takeMcpUpdate = takeMcpUpdate,
       _isClosed = isClosed,
       _publish = publish,
       _lastModel = lastModel,
       _logger = logger;

  final SessionId _id;
  final Agent _agent;
  final PermissionPolicy _policy;
  final ToolRegistry _registry;
  final SessionWriter _writer;
  final List<AgentDefinition> _agents;
  final ModelCatalog Function() _catalogOf;
  final StreamFunction Function() _streamOf;
  final CoreConfig Function() _settingsOf;

  /// Сборка системного промпта для режима и агента.
  final String Function(ModeId mode, AgentDefinition? agent) _compose;
  final bool Function() _takeMcpUpdate;
  final bool Function() _isClosed;
  final void Function(AgentEvent event) _publish;
  final LastModelStore? _lastModel;
  final Logger _logger;

  /// Режим сессии; режим политики во время хода может отставать от него
  /// (см. [_applyMode]).
  ModeId get mode => _mode;
  ModeId _mode;

  /// Выбранная модель; идущий ход получает её на границе шага.
  ModelRef get model => _model;
  ModelRef _model;

  /// Усилие рассуждения; в ссылку модели входит, только если она рассуждает.
  ReasoningEffort get effort => _effort;
  ReasoningEffort _effort;

  /// Имя выбранного агента; без выбора — `default`.
  String get agentName => _activeAgent?.name ?? defaultAgentName;

  /// Выбранный агент; `null` — `default`.
  AgentDefinition? _activeAgent;

  /// Агент, по набору которого проверяются вызовы. Совпадает с
  /// [_activeAgent], кроме выбора посреди хода: пакет текущего шага
  /// проверяется прежним набором, новый действует со следующего шага (D11,
  /// как режим политики).
  AgentDefinition? _enforcedAgent;

  /// Режим и модель на момент перехода из `default` (D11): от них считаются
  /// возврат к `default` и переход между агентами.
  ({ModeId mode, ModelRef model})? _agentBase;

  /// Режим конфигурации сессии — пол для режима определения агента (D11, OQ3).
  final ModeId _modeFloor;

  /// Агент выбран во время хода: схемы и промпт доедут на границе шага.
  var _agentPending = false;

  /// Новая модель, которую идущий ход получит на границе шага.
  ModelRef? _pendingModel;

  /// Функция модели прежнего снимка, закреплённая за сессией, чья модель
  /// исчезла из каталога (D8, «Модель сессии исчезла из каталога»).
  StreamFunction? _pinnedStream;

  /// Модель, о которой уже записано `config.reload.model_orphaned`: одна
  /// запись на сессию и модель.
  final _orphanLogged = <String>{};

  /// Вызов функции модели шага: закреплённая или текущая.
  AssistantMessageEventStream stream(
    ModelRef model,
    LlmContext context, {
    CancelToken? cancel,
  }) => (_pinnedStream ?? _streamOf())(model, context, cancel: cancel);

  /// Очередь смен конфигурации: хвост предыдущей смены (см. [_serial]).
  Future<void> _configTail = Future<void>.value();

  /// Число начатых и стоящих в очереди смен (см. [work]).
  var _unfinished = 0;

  /// Номер последней смены конфигурации (для [ConfigChangeResult.changeId]).
  var _changeSeq = 0;

  /// Выполняет смену конфигурации строго после всех ранее начатых.
  ///
  /// Почему: `setMode`, `setModel`, `setEffort` и `setAgent` читают состояние
  /// сессии, делают `await` на запись журнала и только потом дописывают
  /// результат; два параллельных вызова (два запроса клиента) перемешивались
  /// и портили базу агента и режим (ревью итерации 3). Очередь делает итог
  /// параллельных вызовов равным последовательному, а `next*`/`base`
  /// вычисляются уже под очередью.
  ///
  /// Сбой операции возвращается её вызывающему и не блокирует хвост. Вызов
  /// изнутри операции (вложенный `setMode`) запрещён: внутри используются
  /// `_applyMode`/`_applyModel`, иначе очередь ждала бы сама себя.
  Future<T> _serial<T>(Future<T> Function(int changeId) operation) {
    final changeId = ++_changeSeq;
    final run = _configTail.then((_) {
      // Закрытие дожидается начатой смены, а стоявшие в очереди отклоняются.
      if (_isClosed()) {
        throw StateError('the session is closed');
      }
      return operation(changeId);
    });
    _unfinished++;
    void finish() => _unfinished--;
    _configTail = run.then<void>((_) => finish(), onError: (_) => finish());
    return run;
  }

  /// Хвост очереди смен: закрытие ждёт начатую смену до закрытия журнала.
  /// Ошибкой не завершается.
  Future<void> get settled => _configTail;

  /// Незаконченные смены; `null` — их нет. Ошибкой не завершается.
  ///
  /// Почему: ход, начатый посреди смены, взял бы её как смену во время хода, и
  /// первый шаг пошёл бы по прежнему, возможно более мягкому режиму
  /// (design.md change `apply-agent-mode-atomically`, D1).
  ///
  /// Как использовать: `prompt()` ждёт, пока значение не станет `null`, и
  /// занимает слот хода без `await` после последней проверки.
  Future<void>? get work => _unfinished == 0 ? null : _configTail;

  /// Начало хода: выбор агента и режим, отложенные прошлым ходом, действуют
  /// сразу, набор MCP-инструментов обновляется до первого запроса (D6, D11).
  void beginTurn() {
    // Выбор агента между ходами уже в `_agent`; отложенный флаг прошлого хода
    // не нужен.
    _agentPending = false;
    _flushPendingPolicyMode();
    _applyMcpUpdate();
  }

  /// `AgentSession.setModel`.
  Future<ConfigChangeResult> setModel(ModelId id) => _serial((changeId) async {
    final model =
        _catalogOf().resolve(id, effort: _effort) ??
        (throw ArgumentError.value(id.value, 'id', 'not in the model catalog'));
    _applyModel(model);
    await _recordModel(model);
    // После `model_change` внутри той же `_serial`: две быстрые смены пишут
    // память в порядке операций (D6 change `optional-default-model`,
    // «Гонки»).
    await rememberLastModel(_lastModel, model, _logger, _id);
    return ConfigChangeResult(changeId: changeId, model: model);
  });

  /// Каталог моделей заменён перезагрузкой (D8, «Модель сессии исчезла из
  /// каталога»). Модель, бывшая в прежнем каталоге и пропавшая из нового,
  /// остаётся модели сессии, а сессия закрепляется за функцией модели прежнего
  /// снимка до смены модели; `config.reload.model_orphaned` пишется один раз
  /// на сессию и модель. Модель вернулась в каталог — закрепление снимается.
  void afterCatalogReplaced({
    required ModelCatalog before,
    required ModelCatalog after,
    required StreamFunction previousStream,
  }) {
    final id = ModelId('${_model.provider}/${_model.id}');
    if (after.resolve(id) != null) {
      _pinnedStream = null;
      return;
    }
    if (_pinnedStream == null && before.resolve(id) != null) {
      _pinnedStream = previousStream;
    }
    if (_pinnedStream != null && _orphanLogged.add(id.value)) {
      _logger.log(
        LogLevel.info,
        'config.reload.model_orphaned',
        fields: {'session_id': _id.value, 'model': id.value},
      );
    }
  }

  /// Ставит модель сессии без записи в журнал.
  void _applyModel(ModelRef model) {
    // Явная смена модели возвращает сессию на текущую функцию модели.
    _pinnedStream = null;
    _apply(model);
  }

  Future<void> _recordModel(ModelRef model) => _writer.append(
    (id, parent, at) => modelChangeRecord(id, parent, at, model),
  );

  /// `AgentSession.setEffort`.
  Future<void> setEffort(ReasoningEffort effort) => _serial((_) async {
    _effort = effort;
    _apply(
      _catalogOf().resolve(
            ModelId('${_model.provider}/${_model.id}'),
            effort: effort,
          ) ??
          modelWithEffort(_model, _model.supportsReasoning ? effort : null),
    );
    await _writer.append(
      (id, parent, at) => ConfigChangeRecord(
        id: id,
        parentId: parent,
        timestamp: at,
        optionId: 'effort',
        value: effort.name,
      ),
    );
  });

  /// Модель следующего хода — сразу, идущего — на границе шага.
  void _apply(ModelRef model) {
    _model = model;
    _agent.config = _agent.config.copyWith(model: model);
    if (_agent.isRunning) {
      _pendingModel = model;
    } else if (_recheckSubagents(model)) {
      // Между ходами набор схем меняется сразу (D40).
      _agent.tools = _visibleTools();
    }
  }

  /// Граница шага: новая модель и новый набор MCP-инструментов действуют со
  /// следующего запроса, внутри пакета вызовов набор не меняется (D6).
  Future<StepUpdate?> takeStepUpdate() async {
    final model = _pendingModel;
    _pendingModel = null;
    final agentChanged = _agentPending;
    _agentPending = false;
    _flushPendingPolicyMode();
    final mcpChanged = _applyMcpUpdate();
    // Окно зависит и от модели, и от `compaction.context_window_cap`, поэтому
    // пересчёт — на каждой границе шага (D40).
    final subagentsChanged = _recheckSubagents(model ?? _model);
    if (model == null && !mcpChanged && !agentChanged && !subagentsChanged) {
      return null;
    }
    // Схемы и промпт встают вместе: после выбора агента или обновления MCP-
    // инструментов модель видит согласованный набор (D11, D6).
    final toolsChanged = mcpChanged || agentChanged || subagentsChanged;
    return StepUpdate(
      model: model,
      tools: toolsChanged ? _visibleTools() : null,
      systemPrompt: toolsChanged ? _agent.systemPrompt : null,
    );
  }

  /// Забирает ожидающее обновление MCP-инструментов: реестр сессии, набор
  /// агента и системный промпт (секция `mcp`, §11.5).
  bool _applyMcpUpdate() {
    if (!_takeMcpUpdate()) {
      return false;
    }
    syncTools();
    return true;
  }

  /// Набор инструментов и системный промпт агента — по текущему реестру
  /// сессии: меняются вместе, иначе модель увидит несогласованный набор.
  void syncTools() {
    _agent
      ..tools = _visibleTools()
      ..systemPrompt = _compose(_mode, _activeAgent);
  }

  /// `AgentSession.setMode`.
  Future<ConfigChangeResult> setMode(ModeId mode) => _serial((changeId) async {
    _applyMode(mode, deferPolicy: false);
    await _saveMode(changeId);
    return ConfigChangeResult(changeId: changeId, mode: mode);
  });

  /// Режим политики, который выбор агента во время хода применит на границе
  /// шага: вызовы текущего пакета решаются прежним режимом (D11).
  ModeId? _pendingPolicyMode;

  /// Ставит режим сессии без записи и события.
  ///
  /// Сам режим и промпт меняются сразу; режим политики —
  /// сразу для [setMode] (спека: «со следующего вызова инструмента») и на
  /// границе шага для выбора агента во время хода ([deferPolicy]).
  void _applyMode(ModeId mode, {required bool deferPolicy}) {
    _mode = mode;
    if (deferPolicy && _agent.isRunning) {
      _pendingPolicyMode = mode;
    } else {
      _pendingPolicyMode = null;
      _policy.mode = mode;
    }
    // Режим plan добавляет свою секцию: промпт меняется со следующего хода.
    _agent.systemPrompt = _compose(mode, _activeAgent);
  }

  /// Режим сессии не попал в журнал: запись не удалась, и следующий
  /// [setAgent] должен её дописать (design.md change
  /// `persist-mode-after-journal-failure`, D3).
  var _modeUnsaved = false;

  /// Пишет режим сессии и публикует [ModeChanged].
  ///
  /// Почему `append`, а не событие через писателя: после сбоя записи писатель
  /// пропускает события до следующего хода, и строгий режим молча терялся бы
  /// при загрузке (D1 того же change). Событие уходит и при сбое записи:
  /// режим уже действует, и клиент должен его видеть (D2).
  Future<void> _saveMode(int changeId) async {
    final mode = _mode;
    try {
      await _recordMode(mode);
    } finally {
      _publish(ModeChanged(_id, mode: mode, changeId: changeId));
    }
  }

  /// Пишет `mode_change`; сбой логируется и уходит вызывающему.
  Future<void> _recordMode(ModeId mode) async {
    try {
      await _writer.append(
        (id, parent, at) => ModeChangeRecord(
          id: id,
          parentId: parent,
          timestamp: at,
          modeId: mode.value,
        ),
      );
      _modeUnsaved = false;
    } on Object catch (error, stack) {
      _modeUnsaved = true;
      _logger.log(
        LogLevel.error,
        'session.append.failed',
        fields: {'session_id': _id.value},
        error: error,
        stack: stack,
      );
      rethrow;
    }
  }

  void _flushPendingPolicyMode() {
    _enforcedAgent = _activeAgent;
    if (_pendingPolicyMode case final mode?) {
      _policy.mode = mode;
      _pendingPolicyMode = null;
    }
  }

  /// Схемы сессии за вычетом инструментов вне набора агента (CFG-7, D11).
  List<AgentTool> _visibleTools() => [
    for (final tool in _registry.tools)
      if ((_activeAgent?.allowsTool(tool.name) ?? true) &&
          (tool.name != 'agent' || _subagentsShown))
        tool,
  ];

  /// `agent` показан модели: окно текущей модели не меньше порога (D40).
  /// Пересчитывается на границе шага при смене модели; работающие дети не
  /// прерываются.
  bool _subagentsShown;

  /// Перезагрузка конфигурации могла изменить `compaction.context_window_cap`
  /// и с ним окно (D40): между ходами набор схем меняется сразу, во время
  /// хода — на границе шага (`takeStepUpdate` пересчитывает каждый шаг).
  void afterSettingsReloaded() {
    if (!_agent.isRunning && _recheckSubagents(_model)) {
      _agent.tools = _visibleTools();
    }
  }

  /// Новое значение видимости `agent` для модели [model] с логом перехода;
  /// `true` — набор схем изменился.
  bool _recheckSubagents(ModelRef model) {
    if (_registry.lookup('agent') == null) {
      return false;
    }
    final ok = subagentWindowOk(
      model,
      _settingsOf().compaction.contextWindowCap,
    );
    if (ok == _subagentsShown) {
      return false;
    }
    _subagentsShown = ok;
    _logger.log(
      LogLevel.info,
      ok ? 'subagent.available' : 'subagent.unavailable',
      fields: {
        'session_id': _id.value,
        if (!ok) 'reason': 'context_window',
        'window': effectiveContextWindow(
          model,
          cap: _settingsOf().compaction.contextWindowCap,
        ),
        'min_window': CompactionSettings.minSubagentContextWindow,
      },
    );
    return true;
  }

  /// Текст отказа для инструмента реестра, которого нет в наборе агента;
  /// `null` — инструмент не отфильтрован агентом (его просто нет).
  String? unavailableText(String toolName) {
    final active = _enforcedAgent;
    if (active == null ||
        active.allowsTool(toolName) ||
        _registry.lookup(toolName) == null) {
      return null;
    }
    return 'Tool not available for agent ${active.name}: $toolName';
  }

  /// `AgentSession.setAgent`.
  Future<ConfigChangeResult> setAgent(String name) =>
      _serial((changeId) => _setAgentNow(name, changeId));

  Future<ConfigChangeResult> _setAgentNow(String name, int changeId) async {
    if (_isClosed()) {
      throw StateError('the session is closed');
    }
    final AgentDefinition? target;
    if (name == defaultAgentName) {
      target = null;
    } else {
      target =
          _agents.where((a) => a.name == name).firstOrNull ??
          (throw ArgumentError.value(
            name,
            'name',
            'not an agent of the session',
          ));
    }
    // Незаписанный режим — раньше выбора: иначе успешный выбор агента без
    // своего режима скрыл бы потерю, а база в журнале была бы неверной
    // (design.md change `persist-mode-after-journal-failure`, D3).
    if (_modeUnsaved) {
      await _recordMode(_mode);
    }
    if (target?.name == _activeAgent?.name) {
      return ConfigChangeResult(changeId: changeId);
    }
    // Запись выбора — раньше любых изменений: если она не удалась, сессия
    // остаётся с прежним агентом, и повторный вызов не выйдет досрочно (D3
    // change `apply-agent-mode-atomically`). Она же идёт раньше
    // `model_change`/`mode_change`: по ней `loadSession` находит базу — режим
    // и модель до этой записи (D11).
    await _writer.append(
      (id, parent, at) => ConfigChangeRecord(
        id: id,
        parentId: parent,
        timestamp: at,
        optionId: 'agent',
        value: name,
      ),
    );
    // База запоминается только при переходе из `default`; `default` её
    // возвращает и забывает (D11).
    final base = _agentBase ?? (mode: _mode, model: _model);
    final wantedMode = target?.mode;
    // Пол режима — режим конфигурации, а не текущий: пользователь мог сам
    // перейти в `accept-edits`, и агент `accept-edits` не должен отказывать;
    // но смягчить режим ниже конфига выбор агента не может (OQ3).
    final modeApplied = wantedMode == null || wantedMode.fitsFloor(_modeFloor);
    final nextMode = target == null || !modeApplied || wantedMode == null
        ? base.mode
        : wantedMode;
    // Ссылка пересобирается с усилием сессии: база из журнала хранится без
    // него (§2.12.3).
    final wanted = target?.model ?? base.model;
    final nextModel =
        _catalogOf().resolve(
          ModelId('${wanted.provider}/${wanted.id}'),
          effort: _effort,
        ) ??
        wanted;

    // С этого места и до записи `model_change` нет ни одного `await`: граница
    // шага видит либо прежнего агента целиком, либо нового вместе с его
    // режимом и моделью (design.md change `apply-agent-mode-atomically`, D2).
    final modelChanged =
        nextModel.provider != _model.provider || nextModel.id != _model.id;
    final modeChanged = nextMode != _mode;
    _activeAgent = target;
    if (!_agent.isRunning) {
      _enforcedAgent = target;
    }
    _agentBase = target == null ? null : base;
    _agentPending = _agent.isRunning;
    if (modelChanged) {
      _applyModel(nextModel);
    }
    if (modeChanged) {
      // Режим политики — со следующего шага: остальные вызовы пакета решаются
      // прежним режимом (D11).
      _applyMode(nextMode, deferPolicy: true);
    }
    syncTools();
    if (!modeApplied) {
      _logger.log(
        LogLevel.warning,
        'agent.mode.not_applied',
        fields: {
          'session_id': _id.value,
          'agent': name,
          'mode': wantedMode!.value,
          'floor': _modeFloor.value,
        },
      );
    }
    _logger.log(
      LogLevel.info,
      'agent.selected',
      fields: {
        'session_id': _id.value,
        'agent': name,
        'source': target?.source,
        'model': '${_model.provider}/${_model.id}',
        'mode': _mode.value,
        'mode_applied': modeApplied,
        'tools': _visibleTools().length,
      },
    );
    try {
      if (modelChanged) {
        await _recordModel(nextModel);
      }
    } finally {
      // Режим уже действует: сбой записи модели не должен оставить журнал и
      // клиента без него (D3 того же change). Ошибка уходит вызывающему.
      if (modeChanged) {
        await _saveMode(changeId);
      }
    }

    return ConfigChangeResult(
      changeId: changeId,
      mode: modeChanged ? nextMode : null,
      model: modelChanged ? nextModel : null,
    );
  }

  /// Возвращает агента журнала при `loadSession` (D11, D14): режим и модель
  /// восстановлены из собственных записей, здесь только состояние агента.
  ///
  /// База режима зажимается полом конфигурации (fail-closed): конфигурацию
  /// могли ужесточить после записи, и возврат к `default` не должен дать
  /// режим мягче пола. Пропавшее определение пишет в журнал
  /// `config_change {agent: default}` (как `session.model.not_restored`):
  /// иначе поздний `loadSession` считал бы базу от устаревшего перехода.
  ///
  /// [modeRecorded] — после выбора агента в журнале есть `mode_change`. Если
  /// её нет, а режим определения строже восстановленного, запись потеряна
  /// (сбой журнала или падение процесса между записями): действует режим
  /// определения (design.md change `persist-mode-after-journal-failure`, D4).
  /// Смягчить режим это правило не может. Режим мягче пола конфигурации не
  /// применяется: его отклонил бы и сам выбор, потери тут нет.
  Future<void> restoreAgent(
    String? name, {
    required bool modeRecorded,
    required ModeId baseMode,
    required ModelRef baseModel,
  }) async {
    if (name == null || name == defaultAgentName) {
      return;
    }
    final definition = _agents.where((a) => a.name == name).firstOrNull;
    if (definition == null) {
      _logger.log(
        LogLevel.warning,
        'agent.definition.missing',
        fields: {'session_id': _id.value, 'agent': name},
      );
      await _writer.append(
        (id, parent, at) => ConfigChangeRecord(
          id: id,
          parentId: parent,
          timestamp: at,
          optionId: 'agent',
          value: defaultAgentName,
        ),
      );
      return;
    }
    _activeAgent = definition;
    _enforcedAgent = definition;
    _agentBase = (
      mode: baseMode.fitsFloor(_modeFloor) ? baseMode : _modeFloor,
      model: baseModel,
    );
    _agent
      ..tools = _visibleTools()
      ..systemPrompt = _compose(_mode, definition);
    final wanted = definition.mode;
    if (modeRecorded ||
        wanted == null ||
        wanted == _mode ||
        !wanted.fitsFloor(_mode) ||
        !wanted.fitsFloor(_modeFloor)) {
      return;
    }
    _logger.log(
      LogLevel.warning,
      'agent.mode.restored',
      fields: {
        'session_id': _id.value,
        'agent': name,
        'journal': _mode.value,
        'mode': wanted.value,
      },
    );
    _applyMode(wanted, deferPolicy: false);
    try {
      await _recordMode(wanted);
    } on Object {
      // Уже в логе. Режим действует, а следующая загрузка применит то же
      // правило: отказывать в открытии сессии незачем.
    }
  }
}

/// Запись `model_change` о модели [model]: одна форма для создания, загрузки и
/// смены.
ModelChangeRecord modelChangeRecord(
  String id,
  String? parent,
  DateTime at,
  ModelRef model,
) => ModelChangeRecord(
  id: id,
  parentId: parent,
  timestamp: at,
  provider: model.provider,
  modelId: model.id,
  baseUrl: model.baseUrl.toString(),
);

/// Ссылка [model] с другим усилием: для модели, которой нет в каталоге
/// (§2.12.3).
ModelRef modelWithEffort(ModelRef model, ReasoningEffort? effort) => ModelRef(
  provider: model.provider,
  id: model.id,
  api: model.api,
  baseUrl: model.baseUrl,
  contextWindow: model.contextWindow,
  maxOutputTokens: model.maxOutputTokens,
  cost: model.cost,
  supportsImages: model.supportsImages,
  supportsReasoning: model.supportsReasoning,
  reasoningEffort: effort,
  hiddenReasoning: model.hiddenReasoning,
  thinkingMode: model.thinkingMode,
  supportsTools: model.supportsTools,
);

/// Запись явного выбора в порт последней модели (design.md change
/// `optional-default-model`, D6).
///
/// Почему отдельная функция: три точки (`createSession(spec.model)`,
/// `loadSession(model:)`, `setModel`) пишут одинаково, и сбой памяти не должен
/// ломать ни одну из них (приоритет 4: модель сессии уже в журнале).
///
/// Как использовать: вызывать после записи `model_change` в журнал; [port]
/// `null` — память не подключена, вызов ничего не делает. Сбой перехватывается
/// и логируется `model.last_used.write_failed {session_id, reason}` с именем
/// типа ошибки, без её текста (путь или секрет в сообщении); наружу ничего не
/// бросается.
Future<void> rememberLastModel(
  LastModelStore? port,
  ModelRef model,
  Logger logger,
  SessionId sessionId,
) async {
  if (port == null) {
    return;
  }
  try {
    await port.write(ModelId('${model.provider}/${model.id}'));
  } on Object catch (error) {
    logger.log(
      LogLevel.warning,
      'model.last_used.write_failed',
      fields: {
        'session_id': sessionId.value,
        'reason': error.runtimeType.toString(),
      },
    );
  }
}
