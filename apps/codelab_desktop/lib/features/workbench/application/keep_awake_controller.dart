import 'dart:async';

import 'package:codelab_client_acp/codelab_client_acp.dart' show Logger;
import 'package:codelab_client_core/codelab_client_core.dart'
    show ClientWorkspace, Connected, WorkspaceState;

import '../../../core/platform/keep_awake_preferences.dart';
import '../../../core/platform/system_sleep_blocker.dart';

/// Держит системный wake lock, пока в любой сессии идёт ход или ждёт approval.
///
/// Почему: долгий ход не должен прерываться засыпанием машины (change
/// `add-session-management-actions`, D6; spec app-settings «Запрет сна во время
/// активной сессии на странице General»). Политика «когда держать» — здесь, а
/// не в виджете и не в порте: порт [SystemSleepBlocker] только берёт и
/// отпускает лок.
///
/// Для чего: ref-counted и идемпотентный — один системный лок на любое число
/// активных сессий. «Активная» — `SessionStatusView.isBusy` (идущий ход,
/// отмена; ожидание approval внутри `running`, Q2) при установленном
/// соединении. Лок берётся на переходе 0 -> N и отпускается на N -> 0, при
/// выключении настройки, разрыве соединения, удалении сессии (строка исчезла
/// из `WorkspaceState.sessions`) и [dispose] (выход из app). Лок держит
/// бодрым только локальный компьютер: в режиме WebSocket удалённый хост вне
/// контроля клиента (D6).
///
/// Как использовать: composition root создаёт контроллер один раз на окно
/// (`CodeLabRootLifecycle` закрывает его шагом `keep_awake`). Настройку
/// переключает [setEnabled] (страница General), состояние сессий читается из
/// `ClientWorkspace.state` — собственной копии состояния нет. Сбой порта
/// логируется (`keepawake.acquire.failed`, `keepawake.release.failed`, без
/// текста ошибки и путей) и ход не роняет; после сбоя `acquire` повторная
/// попытка — только на следующем переходе 0 -> N, а не на каждом состоянии
/// (один журнал на эпизод). Подписка одна и отменяется в [dispose].
final class KeepAwakeController {
  KeepAwakeController({
    required ClientWorkspace workspace,
    required SystemSleepBlocker blocker,
    required KeepAwakePreferences preferences,
    Logger? logger,
  }) : _blocker = blocker,
       _preferences = preferences,
       _logger = logger {
    _subscription = workspace.state.listen(_onState);
    _active = _countActive(workspace.current);
    ready = _load();
  }

  final SystemSleepBlocker _blocker;
  final KeepAwakePreferences _preferences;
  final Logger? _logger;
  late final StreamSubscription<WorkspaceState> _subscription;

  /// Завершается, когда настройка прочитана и лок приведён в соответствие.
  late final Future<void> ready;

  /// До чтения настройки лок не берётся: значение неизвестно.
  bool? _enabled;
  int _active = 0;
  bool _held = false;

  /// Попытка `acquire` в этом эпизоде уже провалилась (не повторять на каждом
  /// состоянии).
  bool _acquireFailed = false;
  bool _disposed = false;

  /// Очередь приведения лока: вызовы порта идут строго по одному.
  Future<void> _tail = Future<void>.value();

  /// Платформа умеет держать лок; иначе настройка недоступна.
  bool get isSupported => _blocker.isSupported;

  /// Настройка включена (до чтения — `false`).
  bool get enabled => _enabled ?? false;

  /// Сколько сессий сейчас активны (для тестов и диагностики).
  int get activeSessions => _active;

  /// Лок сейчас взят.
  bool get isHeld => _held;

  Future<void> _load() async {
    final stored = await _preferences.load();
    if (_disposed) return;
    _enabled = stored;
    await _reconcile();
  }

  /// Включает или выключает настройку: выключение немедленно отпускает лок.
  /// Запись значения делает вызывающий (страница): контроллер владеет только
  /// применением.
  Future<void> setEnabled(bool value) {
    _enabled = value;
    return _reconcile();
  }

  int _countActive(WorkspaceState state) {
    if (state.connection is! Connected) return 0;
    return state.sessions.where((s) => s.status.isBusy).length;
  }

  void _onState(WorkspaceState state) {
    if (_disposed) return;
    _active = _countActive(state);
    unawaited(_reconcile());
  }

  /// Выход из app: отпускает лок и больше не реагирует на состояния.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _subscription.cancel();
    await _enqueue(() async {
      if (_held) await _release();
    });
  }

  Future<void> _reconcile() => _enqueue(() async {
    if (_disposed) return;
    final want = _active > 0 && (_enabled ?? false) && _blocker.isSupported;
    if (want && !_held && !_acquireFailed) {
      await _acquire();
    } else if (!want) {
      // Новый эпизод: следующий переход 0 -> N снова пробует `acquire`.
      _acquireFailed = false;
      if (_held) await _release();
    }
  });

  Future<void> _acquire() async {
    try {
      await _blocker.acquire();
      _held = true;
    } on Object catch (error) {
      _acquireFailed = true;
      _logger?.warning(
        'keepawake.acquire.failed',
        context: {'error_type': error.runtimeType.toString()},
      );
    }
  }

  Future<void> _release() async {
    // Лок считается отпущенным независимо от исхода: повторять `release` на
    // каждом состоянии нечем, а сбой пишется в журнал.
    _held = false;
    try {
      await _blocker.release();
    } on Object catch (error) {
      _logger?.warning(
        'keepawake.release.failed',
        context: {'error_type': error.runtimeType.toString()},
      );
    }
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.catchError((Object _) {});
    return next;
  }
}
