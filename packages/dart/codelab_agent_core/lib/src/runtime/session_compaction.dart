import 'dart:async';

import '../cancel/cancel_token.dart';
import '../compaction/compaction_overrides.dart';
import '../compaction/compactor.dart';
import '../compaction/estimate.dart';
import '../compaction/settings.dart';
import '../compaction/summarizer.dart';
import '../host/services.dart';
import '../llm/messages.dart';
import '../llm/model_ref.dart';
import '../llm/stream_function.dart';
import '../loop/agent.dart';
import '../loop/agent_events.dart';
import '../loop/loop_config.dart';
import '../session/projections.dart';
import '../session/session_writer.dart';
import '../skills/skill_catalog.dart';
import '../skills/skills_config.dart';
import '../util/logger.dart';

/// Сжатие контекста одной сессии: оценка размера, якорь последнего сжатия и
/// четыре точки срабатывания (agent-compaction; §9.5).
///
/// Почему отдельный класс: якорь, транскрипт и фоновое сжатие обязаны меняться
/// согласованно (R3), и это правило легче удержать, когда у них один владелец.
///
/// Для чего: решает, *когда* сжимать, и принимает итог в транскрипт агента;
/// *как* сжимать, решает компактор (`compaction/compactor.dart`).
///
/// Как использовать: создаёт сессия. Цикл зовёт [estimate] и [emergency],
/// сессия — [afterTurn] после удачного хода, [compactNow] по `/compact` и
/// [adoptLoaded] при загрузке. Перед ходом и при закрытии сессия ждёт
/// [background]; закрытие сначала зовёт [cancelBackground].
final class SessionCompaction {
  /// [stream] — функция модели сессии; [currentModel] — модель, полная ссылка
  /// на которую ставится ответам из журнала. [emit] пишет событие в журнал и
  /// публикует его.
  SessionCompaction({
    required SessionId sessionId,
    required Agent agent,
    required SessionWriter writer,
    required StreamFunction stream,
    required ModelRef Function() currentModel,
    required Future<void> Function(AgentEvent event) emit,
    required this.overrides,
    required SkillCatalog skills,
    required SkillsConfig skillsConfig,
    required AgentCoreServices services,
    required Logger logger,
  }) : _sessionId = sessionId,
       _agent = agent,
       _writer = writer,
       _stream = stream,
       _currentModel = currentModel,
       _emit = emit,
       _skills = skills,
       _skillsConfig = skillsConfig,
       _services = services,
       _logger = logger;

  final SessionId _sessionId;
  final Agent _agent;
  final SessionWriter _writer;
  final StreamFunction _stream;
  final ModelRef Function() _currentModel;
  final Future<void> Function(AgentEvent event) _emit;
  final SkillCatalog _skills;
  final SkillsConfig _skillsConfig;
  final AgentCoreServices _services;
  final Logger _logger;

  /// Переопределения сжатия; `null` — capability `compaction` выключена.
  /// Сессия обновляет их на границе хода из применённого снимка
  /// (`compaction.*` — со следующего хода, D8).
  CompactionOverrides? overrides;

  Future<void>? _background;
  CancelTokenSource? _backgroundCancel;

  /// Якорь на последнее сжатие активной ветки (§9.3; design.md change
  /// `anchor-context-estimate-after-compaction`, D3).
  ///
  /// Почему хранится здесь: цикл и оценщик не знают журнала, а после сжатия в
  /// контексте нет ответа с usage — без якоря оценка падала бы на эвристику,
  /// завышающую промпт и схемы. Меняется только в [_adopt], в том числе при
  /// загрузке сессии (D5), синхронно с заменой транскрипта; при аварийном
  /// сжатии транскрипт цикл заменит сам, а якорь нужен до следующей оценки
  /// `preflight`. `null` — сжатия нет или `tokensAfter ≤ 0` (D6).
  ///
  /// Правило (R3): операция, которая строит транскрипт из журнала внутри
  /// открытой сессии, обязана менять и якорь — через [_adopt].
  CompactionAnchor? _compactionAnchor;

  /// Фоновое сжатие после хода; `null` — не идёт. Не завершается ошибкой:
  /// сбой уходит в лог и событие. Следующий ход ждёт его (§9.5).
  Future<void>? get background => _background;

  /// Прерывает фоновое сжатие; конца дожидается вызывающий через [background].
  void cancelBackground(Object reason) => _backgroundCancel?.cancel(reason);

  /// Единый оценщик сессии: `preflight`, `ModelRequested`, `StepEnded`,
  /// `afterTurn` и «до» компактора считают одной функцией с якорем сжатия
  /// (CMP-11, D3).
  int estimate(LlmContext c) => estimateContextTokens(
    c.messages,
    systemPrompt: c.systemPrompt,
    tools: c.tools,
    compaction: _compactionAnchor,
  );

  /// Принимает историю загруженной сессии. Зовётся после восстановления
  /// агента журнала: его промпт и схемы известны только тогда, а `raw` якоря
  /// считается по ним (D5).
  void adoptLoaded(LlmContextProjection p) => _adopt(
    p,
    systemPrompt: _agent.systemPrompt,
    tools: _schemas,
    transcript: true,
    source: 'load',
  );

  /// Принимает проекцию журнала: якорь сжатия и (если [transcript]) транскрипт
  /// агента — вместе, в одном синхронном методе (R3, D3).
  ///
  /// Почему один метод: если транскрипт строится из журнала, а якорь остаётся
  /// прежним, оценка считала бы новый контекст от старого `tokensAfter`.
  /// Вызывают: колбэк сжатия `afterTurn` и `manual` (`transcript: true`),
  /// аварийное сжатие (`transcript: false` — транскрипт цикл заменит сам после
  /// хода, а якорь нужен до следующей оценки `preflight`) и загрузка сессии
  /// после `SessionOptions.restoreAgent`. [systemPrompt] и [tools] — те, по
  /// которым считался `tokensAfter` (снятые на старте `_compact`, а при
  /// загрузке — агента журнала): `raw` якоря обязан считаться по ним (D1, D7).
  /// [source] — `compaction` или `load` для лога `compaction.anchor`.
  void _adopt(
    LlmContextProjection p, {
    required String systemPrompt,
    required List<ToolSchema> tools,
    required bool transcript,
    required String source,
  }) {
    if (transcript) {
      _agent.replaceTranscript(_withModel(p.messages));
    }
    final anchor = compactionAnchorOf(
      p,
      systemPrompt: systemPrompt,
      tools: tools,
    );
    _compactionAnchor = anchor;
    if (anchor != null) {
      // Только числа: тексты резюме и сообщений в лог не идут (§16).
      _logger.log(
        LogLevel.debug,
        'compaction.anchor',
        fields: {
          'session_id': _sessionId.value,
          'tokens': anchor.tokens,
          'raw': anchor.raw,
          'source': source,
        },
      );
    }
  }

  /// Ответы своей модели получают полную ссылку: журнал хранит только
  /// провайдера и id (§2.2).
  List<Message> _withModel(List<Message> messages) {
    final model = _currentModel();
    return [
      for (final message in messages)
        if (message is AssistantMessage &&
            message.model.provider == model.provider &&
            message.model.id == model.id)
          message.copyWith(model: model)
        else
          message,
    ];
  }

  int get _window => effectiveContextWindow(
    _agent.config.model,
    cap: overrides?.contextWindowCap,
  );

  CompactionSettings get _settings =>
      CompactionSettings.forWindow(_window, overrides: overrides);

  List<ToolSchema> get _schemas => [
    for (final tool in _agent.tools) tool.toSchema(),
  ];

  /// Сжатие журнала сессии по §9.8 с суммаризатором над моделью сессии
  /// (design.md, D8).
  Future<CompactionOutcome> _compact(
    CompactionTrigger trigger,
    CancelToken cancel, {
    required bool adoptTranscript,
    void Function(LlmContextProjection projection)? onCompacted,
    String? focus,
  }) {
    final model = _agent.config.model;
    final settings = _settings;
    // Промпт и схемы фиксируются на старте: компактор считает `tokensAfter` по
    // ним, поэтому и `raw` якоря — по ним, даже если режим сменится, пока идёт
    // фоновое сжатие (D1, D7).
    final systemPrompt = _agent.systemPrompt;
    final tools = _schemas;
    return compact(
      writer: _writer,
      trigger: trigger,
      summarize: modelSummarizer(
        stream: _stream,
        model: model,
        sessionId: _sessionId,
        settings: settings,
        clock: _services.clock,
      ),
      settings: settings,
      window: _window,
      systemPrompt: systemPrompt,
      tools: tools,
      ids: _services.ids,
      clock: _services.clock,
      cancel: cancel,
      emit: _emit,
      // Якорь и транскрипт меняются синхронно, без `await` между ними (D3);
      // каждый проход вызывает колбэк, остаётся якорь последнего записанного.
      onCompacted: (p) {
        _adopt(
          p,
          systemPrompt: systemPrompt,
          tools: tools,
          transcript: adoptTranscript,
          source: 'compaction',
        );
        onCompacted?.call(p);
      },
      focus: focus,
      logger: _logger,
      skillCatalog: _skills,
      skillsConfig: _skillsConfig,
      anchor: _compactionAnchor,
    );
  }

  /// Ручное сжатие по `/compact [focus]` (design.md change
  /// `add-agent-builtin-slash-commands`, D5; §9.5).
  ///
  /// Почему здесь, а не в `BuiltinCommands`: компактор работает с писателем
  /// журнала и транскриптом агента. Фоновое `afterTurn` к этому моменту уже
  /// дождались в начале `prompt()`, а слот хода исключает параллельный промпт:
  /// двух сжатий одной ветки одновременно нет. Свежие [overrides] ставит
  /// сессия до вызова.
  Future<CompactionOutcome> compactNow(String? focus, CancelToken cancel) =>
      _compact(
        CompactionTrigger.manual,
        cancel,
        adoptTranscript: true,
        focus: focus,
      );

  /// Аварийное сжатие цикла (`preflight`, `overflow`): новый контекст шага
  /// из проекции; транскрипт агента цикл заменит сам после хода.
  Future<LoopContext?> emergency(
    EmergencyCause cause,
    CancelToken cancel,
  ) async {
    LlmContextProjection? projection;
    final outcome = await _compact(
      cause == EmergencyCause.preflight
          ? CompactionTrigger.preflight
          : CompactionTrigger.overflow,
      cancel,
      adoptTranscript: false,
      onCompacted: (p) => projection = p,
    );
    if (outcome is! Compacted || projection == null) {
      return null;
    }
    return LoopContext(
      systemPrompt: _agent.systemPrompt,
      messages: _withModel(projection!.messages),
      tools: _agent.tools,
    );
  }

  /// `afterTurn` (§9.5): оценка выше порога — сжатие в фоне до следующего
  /// `prompt()`, который ждёт [background].
  void afterTurn() {
    if (overrides == null) {
      return;
    }
    final tokens = estimateContextTokens(
      _agent.messages,
      systemPrompt: _agent.systemPrompt,
      tools: _schemas,
      compaction: _compactionAnchor,
    );
    if (!shouldCompact(tokens, _window, _settings)) {
      return;
    }
    final source = CancelTokenSource();
    _backgroundCancel = source;
    _background = _runBackground(source.token).whenComplete(() {
      _background = null;
      _backgroundCancel = null;
    });
  }

  Future<void> _runBackground(CancelToken cancel) async {
    try {
      await _compact(
        CompactionTrigger.afterTurn,
        cancel,
        adoptTranscript: true,
      );
    } on CancelledException catch (error) {
      // Сессия закрывается или отменён `prompt()`, который ждал сжатие:
      // журнал не тронут (CMP-3). Запрос к суммаризатору уже был, поэтому
      // след остаётся в логе.
      _logger.log(
        LogLevel.info,
        'compaction.cancelled',
        fields: {
          'session_id': _sessionId.value,
          'trigger': 'afterTurn',
          'reason': error.reason.runtimeType.toString(),
        },
      );
    } on Object catch (error, stack) {
      // Ошибка фонового сжатия не должна теряться (AGENTS.md §12).
      _logger.log(
        LogLevel.error,
        'compaction.failed',
        fields: {'session_id': _sessionId.value, 'trigger': 'afterTurn'},
        error: error,
        stack: stack,
      );
      await _emit(
        AgentError(
          _sessionId,
          cls: AgentErrorClass.compaction,
          message: 'compaction failed: $error',
        ),
      );
    }
  }
}
