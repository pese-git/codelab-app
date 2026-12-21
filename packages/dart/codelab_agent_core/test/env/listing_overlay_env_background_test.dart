import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../support/fake_background_shell.dart';
import 'resolving_env.dart';

/// agent-execution-env «Порт BackgroundShell»: сценарии «Проброс через
/// ListingOverlayEnv» и «ListingOverlayEnv над env без возможности»
/// (design.md change `add-background-jobs`, D3, правило обёрток; задача 1.5).
///
/// Почему отдельный файл: типов порта ещё нет, импорт сломал бы компиляцию
/// `listing_overlay_env_test.dart`. Конструктор `ListingOverlayEnv(primary,
/// listing)` по тесту сохраняет прежнюю сигнатуру.
void main() {
  late MemoryExecutionEnv listing;

  setUp(() async {
    listing = MemoryExecutionEnv(cwd: '/work');
    await listing.writeText('/work/local/a.txt', 'a');
  });

  test('scenario "Проброс через ListingOverlayEnv": spawn goes to primary, '
      'not to listing', () async {
    final primary = FakeBackgroundShellEnv(MemoryExecutionEnv(cwd: '/work'));
    // Env листинга тоже с портом, чтобы различить, кому ушёл вызов.
    final listingWithPort = FakeBackgroundShellEnv(listing);
    final env = ListingOverlayEnv(primary, listingWithPort);

    expect(env, isA<BackgroundShell>());
    final result = await (env as BackgroundShell).spawn(
      'sleep 1',
      BackgroundExecOptions(cwd: '/work'),
    );

    expect(result, isA<Ok<BackgroundProcess, ExecError>>());
    expect(primary.spawnCalls, ['sleep 1 @ /work']);
    expect(listingWithPort.spawnCalls, isEmpty);
  });

  test('the overlay over a primary with the port and a plain listing still '
      'implements the port and DirectoryListing', () async {
    final primary = FakeBackgroundShellEnv(MemoryExecutionEnv(cwd: '/work'));
    final env = ListingOverlayEnv(primary, listing);

    expect(env, isA<BackgroundShell>());
    expect(env, isA<DirectoryListing>());
  });

  test('scenario "ListingOverlayEnv над env без возможности": no port, '
      'listing kept', () async {
    final primary = PlainEnv(MemoryExecutionEnv(cwd: '/work'));
    final listingWithPort = FakeBackgroundShellEnv(listing);
    final env = ListingOverlayEnv(primary, listingWithPort);

    expect(env is BackgroundShell, isFalse);
    expect(env, isA<DirectoryListing>());
  });

  test('BoundedEnv over an overlay without the port has no port', () async {
    final primary = PlainEnv(MemoryExecutionEnv(cwd: '/work'));
    final bounded = await BoundedEnv.wrap(
      ListingOverlayEnv(primary, FakeBackgroundShellEnv(listing)),
      '/work',
    );

    expect(bounded is BackgroundShell, isFalse);
    expect(bounded, isA<DirectoryListing>());
  });

  test('BoundedEnv over an overlay with the port keeps the port', () async {
    final primary = FakeBackgroundShellEnv(MemoryExecutionEnv(cwd: '/work'));
    final bounded = await BoundedEnv.wrap(
      ListingOverlayEnv(primary, listing),
      '/work',
    );

    expect(bounded, isA<BackgroundShell>());
  });
}
