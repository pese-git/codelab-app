import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
// Прямая сборка рантайма над общим хранилищем: второе открытие сессии — это
// второй рантайм над теми же записями («процесс агента перезапущен»). Шов
// тестов, а не публичный API (PKG-5).
import 'package:codelab_agent_core/src/runtime/agent_runtime.dart'
    show AgentRuntimeImpl;
import 'package:codelab_agent_core/src/tools/builtin/exec.dart' show ExecTool;
import 'package:codelab_agent_core/src/tools/registry.dart' show ToolRegistry;
import 'package:codelab_agent_core/testing.dart';

import '../host/core_harness.dart' show inMemoryJournal;
import '../permissions/fake_gate.dart';
import '../support/models.dart';
import '../support/spawning_env.dart';

/// Рантайм «нового процесса агента» над общим хранилищем и пробой.
///
/// Почему не `JobRig`: тому нужны своё хранилище и одна сессия, созданная
/// `createSession`, а здесь сессия открывается из заранее собранного журнала
/// (`loadSession`) над общим хранилищем, с пробой процессов и часами теста,
/// которые тест двигает сам.
///
/// Как использовать: `RecoveryRig(store, probe, steps)`; [clock] — часы теста
/// (иначе свои), [env] — окружение с фоновым shell (иначе `SpawningEnv()`);
/// открытие из журнала — `rig.runtime.loadSession`, новая сессия с фоновым
/// `exec` — `rig.runtime.createSession` и `rig.session.prompt`.
final class RecoveryRig {
  RecoveryRig(
    SessionStore store,
    ProcessProbe? probe,
    List<Map<String, Object?>> steps, {
    bool jobsEnabled = true,
    FakeClock? clock,
    SpawningEnv? env,
  }) : env = env ?? SpawningEnv(),
       clock = clock ?? FakeClock() {
    runtime = AgentRuntimeImpl(
      profile: HostProfile.of('embedded-app-desktop').narrowed({
        ...inMemoryJournal,
        HostCapability.fileListing: const CapabilityOff('тест без листинга'),
      }),
      services: AgentCoreServices(
        baseEnv: this.env,
        gate: FakeGate(),
        logger: logger,
        clock: this.clock,
        ids: SequentialIdGenerator(),
        sessions: store,
        processProbe: probe,
      ),
      config: CoreConfig(
        defaultModel: subagentTestModel,
        jobs: JobsConfig(enabled: jobsEnabled),
      ),
      registry: ToolRegistry()..register(ExecTool()),
      stream: (ref, context, {CancelToken? cancel}) {
        contexts.add(context);
        // Последний шаг повторяется: часть тестов делает больше ходов.
        final step = steps[(contexts.length - 1).clamp(0, steps.length - 1)];
        return ScriptedStreamFunction.fromJson({
          'steps': [step],
        }, clock: this.clock).call(ref, context, cancel: cancel);
      },
    );
  }

  final SpawningEnv env;
  final FakeClock clock;
  final logger = RecordingLogger();
  final contexts = <LlmContext>[];
  late final AgentRuntimeImpl runtime;
  late AgentSession session;
}

/// Открытая из журнала сессия и удобные чтения её запросов к модели.
///
/// Почему: тесты восстановления проверяют, что модель получила (или не
/// получила) уведомление в запросе, а не внутренности сессии.
///
/// Как использовать: после `loadSession` — `RecoveryOpened(rig)`; [prompt]
/// делает ход, [notices] читает уведомления `<job-notice` запроса по номеру.
final class RecoveryOpened {
  RecoveryOpened(this.rig);

  final RecoveryRig rig;

  Future<TurnResult> prompt(String text) =>
      rig.session.prompt([TextContent(text)]);

  /// Тексты уведомлений `<job-notice` в [request]-м запросе к модели.
  List<String> notices(int request) => [
    for (final m in rig.contexts[request].messages.whereType<UserMessage>())
      for (final b in m.content.whereType<TextContent>())
        if (b.text.startsWith('<job-notice')) b.text,
  ];
}

/// Хранилище-обёртка: `open` можно задержать, пока тест не отпустит его.
///
/// Почему: гонка «`close()` начался уже после того, как `loadSession` прошёл
/// ожидание закрытия» (design.md change `add-background-jobs`, D13.5, D13.8)
/// требует детерминированно вклинить `close()` между ожиданием и проверкой
/// владельца; `open` журнала стоит ровно между ними.
///
/// Как использовать: `holdOpen()` — следующие `open` ждут `releaseOpen()`;
/// остальные методы передаются [inner] как есть. [readFirst] — `open` сначала
/// читает журнал, а потом ждёт: снимок остаётся прежним, хотя журнал успевает
/// измениться (гонка «`close()` после чтения», D13.8); [snapshotRead]
/// завершается, когда снимок прочитан, [readStatuses] — статусы записей `job`
/// в нём.
final class GatedOpenStore implements SessionStore {
  GatedOpenStore(this.inner, {this.readFirst = false});

  final SessionStore inner;
  final bool readFirst;
  Completer<void>? _gate;
  var _read = Completer<void>();
  final readStatuses = <String>[];

  Future<void> get snapshotRead => _read.future;

  /// Следующие `open` ждут [releaseOpen].
  void holdOpen() {
    _gate = Completer<void>();
    _read = Completer<void>();
    readStatuses.clear();
  }

  /// Отпускает ждущие `open`.
  void releaseOpen() => _gate?.complete();

  @override
  Future<SessionHeader> readHeader(SessionId id) => inner.readHeader(id);

  @override
  Future<SessionSnapshot> open(SessionId id) async {
    if (!readFirst) {
      await _gate?.future;
      return inner.open(id);
    }
    final snapshot = await inner.open(id);
    final gate = _gate;
    if (gate != null) {
      readStatuses.addAll([
        for (final r in snapshot.records)
          if (r is JobRecord) r.status,
      ]);
      _read.complete();
      await gate.future;
    }
    return snapshot;
  }

  @override
  Future<void> create(SessionHeader header) => inner.create(header);

  @override
  Future<void> append(
    SessionId id,
    SessionRecord record, {
    bool durable = false,
  }) => inner.append(id, record, durable: durable);

  @override
  Future<String> createChild(SessionHeader header) => inner.createChild(header);

  @override
  Future<SessionSnapshot> openChild(
    String journal, {
    required SessionId rootSessionId,
  }) => inner.openChild(journal, rootSessionId: rootSessionId);

  @override
  Future<SessionSnapshot> openChildReadOnly(
    String journal, {
    required SessionId rootSessionId,
  }) => inner.openChildReadOnly(journal, rootSessionId: rootSessionId);

  @override
  Future<void> flush(SessionId id) => inner.flush(id);

  @override
  Future<SessionPage> list({String? cwd, String? cursor, int pageSize = 50}) =>
      inner.list(cwd: cwd, cursor: cursor, pageSize: pageSize);

  @override
  Future<void> close(SessionId id) => inner.close(id);

  @override
  Future<void> delete(SessionId id) => inner.delete(id);
}
