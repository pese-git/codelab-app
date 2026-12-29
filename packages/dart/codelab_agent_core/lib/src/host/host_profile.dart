import '../permissions/modes.dart';

/// Capabilities and profiles of hosts (`agent-core-architecture` §10.2,
/// §10.4). Значения появляются вместе с подсистемами: три — этап 2,
/// `compaction` и `sessionPersistence` — этап 3 (design.md change
/// `add-agent-core-sessions-and-compaction`, D12), `mcp` — этап 8.
enum HostCapability {
  shellExec,
  fileListing,
  interactiveApproval,

  /// Автоматическое и аварийное сжатие контекста (§9).
  compaction,

  /// Журнал на постоянном носителе, `session/load`, `session/list`.
  /// Выключенная — журнал в памяти (`MemorySessionStore`): тесты и хосты
  /// без носителя.
  sessionPersistence,

  /// Подключение MCP-серверов сессии (§10.2; design.md change
  /// `add-agent-mcp-client`, D3). Транспорты — `stdio` (процесс) и `http`
  /// (streamable HTTP); профиль без процессов сужается до `{http}`.
  mcp,

  /// Навыки агента: `SKILL.md` из корней проекта и пользователя, секция
  /// каталога, инструмент `skill` и команды `skill:*` (design.md change
  /// `add-agent-skills`, D11). Во всех профилях `on`; сужает её только профиль
  /// (`profile.<name>.skills: off`, HOST-4). `skills.enabled: false` capability
  /// не трогает: настройка действует на сессии своей папки (Q45).
  skills,

  /// Фоновые команды: `run_in_background` у `exec`, `job_output`, `job_kill`
  /// (design.md change `add-background-jobs`, D3, D15). Встроенные профили —
  /// `{local}`: процессы идут на машине агента. `agent-serve` —
  /// `{acp-terminal, local}`: команда идёт в терминале клиента, объявившего
  /// `terminal`, или локально через env хоста. Без того и другого сессия
  /// остаётся без фона по env сессии (логи `job.session_off` и
  /// `acp.session.background_off`), а не по профилю. Сужает её профиль
  /// (`profile.<name>.background_jobs: off`, HOST-4); `jobs.enabled: false`
  /// capability не трогает (D12).
  backgroundJobs,
}

sealed class CapabilityState {
  const CapabilityState();
}

final class CapabilityOn extends CapabilityState {
  const CapabilityOn();
}

final class CapabilityOff extends CapabilityState {
  const CapabilityOff(this.reason);

  final String reason;
}

final class CapabilityTransport extends CapabilityState {
  const CapabilityTransport(this.transports, this.reason);

  final Set<String> transports;

  /// Why exactly this set.
  final String reason;
}

/// A wiring mistake of the host — found at assembly, not during a turn.
final class HostWiringException implements Exception {
  const HostWiringException(this.message);

  final String message;

  @override
  String toString() => 'HostWiringException: $message';
}

final class HostProfile {
  HostProfile._(
    this.name,
    Map<HostCapability, CapabilityState> states,
    this.defaultMode,
  ) : states = Map.unmodifiable(states);

  /// Встроенные профили §10.4: `agent-serve`, `embedded-cli`,
  /// `embedded-app-desktop`; [ArgumentError] для неизвестного имени.
  factory HostProfile.of(String name) => switch (name) {
    'agent-serve' => HostProfile._(name, const {
      HostCapability.shellExec: CapabilityTransport({
        'acp-terminal',
        'local',
      }, 'клиент объявил terminal или хост предоставил локальное исполнение'),
      HostCapability.fileListing: CapabilityTransport({
        'local',
      }, 'stdio-клиент всегда на той же машине'),
      HostCapability.interactiveApproval: CapabilityTransport({
        'acp',
      }, 'вопрос через session/request_permission'),
      HostCapability.compaction: CapabilityOn(),
      HostCapability.sessionPersistence: CapabilityTransport({
        'jsonl-file',
      }, 'журнал JSONL в \$CODELAB_HOME/sessions'),
      HostCapability.mcp: CapabilityTransport({
        'stdio',
        'http',
      }, 'серверы MCP: процесс клиента и streamable HTTP'),
      HostCapability.skills: CapabilityOn(),
      // Итерация 3 (D15, задача 3.4): как у `shellExec` — терминал клиента
      // ACP или локальное исполнение через env хоста.
      HostCapability.backgroundJobs: CapabilityTransport({
        'acp-terminal',
        'local',
      }, 'клиент объявил terminal или хост предоставил локальное исполнение'),
    }, ModeId.standard),
    // Профили встроенного агента различаются только хостом, а не
    // возможностями: те же состояния и режим, что у `embedded-cli` (§10.4;
    // design.md change `add-embedded-agent-mode`, D4). Отдельное имя нужно
    // сужению `profile.<name>.*` конфига и записи `host.plan` в журнале.
    'embedded-cli' || 'embedded-app-desktop' => HostProfile._(
      name,
      _embeddedStates,
      ModeId.standard,
    ),
    _ => throw ArgumentError.value(name, 'name', 'unknown host profile'),
  };

  /// Состояния профилей встроенного агента (§10.4): `embedded-cli` и
  /// `embedded-app-desktop` совпадают, паритет закреплён golden-тестом
  /// `host_profile_test.dart`.
  static const _embeddedStates = <HostCapability, CapabilityState>{
    HostCapability.shellExec: CapabilityTransport({'local'}, 'процессы хоста'),
    HostCapability.fileListing: CapabilityTransport({'local'}, 'файлы хоста'),
    HostCapability.interactiveApproval: CapabilityTransport({
      'acp',
    }, 'вопрос через встроенный ACP-клиент'),
    HostCapability.compaction: CapabilityOn(),
    HostCapability.sessionPersistence: CapabilityTransport({
      'jsonl-file',
    }, 'журнал JSONL в \$CODELAB_HOME/sessions'),
    HostCapability.mcp: CapabilityTransport({
      'stdio',
      'http',
    }, 'серверы MCP: процессы хоста и streamable HTTP'),
    HostCapability.skills: CapabilityOn(),
    HostCapability.backgroundJobs: CapabilityTransport({
      'local',
    }, 'процессы хоста; итерация 1 — только локальное исполнение'),
  };

  final String name;

  /// An explicit state of every capability (HOST-1).
  final Map<HostCapability, CapabilityState> states;

  /// The mode of a new session (§10.5).
  final ModeId defaultMode;

  bool isOn(HostCapability capability) => states[capability] is! CapabilityOff;

  /// Only narrows (HOST-2): on → transport → off, and a transport to a
  /// subset of itself.
  HostProfile narrowed(Map<HostCapability, CapabilityState> overrides) {
    final next = {...states};
    for (final MapEntry(key: capability, value: state) in overrides.entries) {
      final current = states[capability]!;
      final allowed = switch ((current, state)) {
        (_, CapabilityOff()) => true,
        (CapabilityOn(), _) => true,
        (
          CapabilityTransport(transports: final a),
          CapabilityTransport(transports: final b),
        ) =>
          a.containsAll(b),
        _ => false,
      };
      if (!allowed) {
        throw HostWiringException(
          'capability ${capability.name}: нельзя расширить ${_describe(current)} '
          'до ${_describe(state)} в профиле $name',
        );
      }
      next[capability] = state;
    }
    return HostProfile._(name, next, defaultMode);
  }

  static String _describe(CapabilityState state) => switch (state) {
    CapabilityOn() => 'on',
    CapabilityOff() => 'off',
    CapabilityTransport(:final transports) =>
      '{${(transports.toList()..sort()).join(', ')}}',
  };
}
