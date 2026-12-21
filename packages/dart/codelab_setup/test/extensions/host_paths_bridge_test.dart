import 'package:codelab_setup/codelab_setup.dart';
import 'package:codelab_setup/io.dart' show localHostPaths;
import 'package:test/test.dart';

/// Мост отдаёт клиенту стиль путей хоста: `HostPaths` — из основного бареля,
/// `localHostPaths` — из `io.dart` (change `unify-client-host-paths`, D5,
/// задача 5.1; `unify-host-paths`, D6 «Вид корня навыков»).
///
/// Почему: клиентам (`apps/*`) нельзя импортировать `package:codelab_agent_*`
/// (`AGENTS.md` §5), а `skillsListEdit` без явного стиля считает `C:\skills`
/// относительным и отказывает во вводе согласия на Windows. Клиент обязан
/// получить `HostPaths` и `localHostPaths` из самого моста.
///
/// Файл намеренно НЕ импортирует `package:codelab_agent_core/`: тест красен,
/// пока мост не реэкспортирует `HostPaths`, и зелёным станет только от
/// реэкспорта (задача 5.2). Стиль задан явно, тест идёт на любой ОС.
void main() {
  const rootsKey = 'skills.extra_roots';

  // Недоверенный проект: итога загрузки нет (fail-closed, `projectTrustedIn`).
  AgentConfigSnapshot untrusted() => AgentConfigSnapshot.fromLayers(
    cwd: '/work',
    layers: {
      ConfigLayer.user: const ConfigSnapshot(
        target: ConfigTarget.user(),
        path: '/h/config.yaml',
        fingerprint: 'fp',
        values: {},
      ),
    },
    loaded: const ConfigLoadResult(),
    secrets: const SecretBackendInfo(id: 'file', writable: true),
  );

  test('localHostPaths из io.dart — значение типа HostPaths из основного '
      'бареля', () {
    final HostPaths style = localHostPaths;

    expect(style, anyOf(HostPaths.posix, HostPaths.windows));
  });

  test(
    r'HostPaths.windows: C:\skills — абсолютный корень, согласие выдаётся',
    () {
      final result = skillsListEdit(
        untrusted(),
        rootsKey,
        r'C:\skills',
        present: true,
        hostPaths: HostPaths.windows,
      );

      expect(result, isA<SkillsListPlan>(), reason: '$result');
    },
  );

  test(r'HostPaths.posix: C:\skills по-прежнему относительный — отказ', () {
    final result = skillsListEdit(
      untrusted(),
      rootsKey,
      r'C:\skills',
      present: true,
      hostPaths: HostPaths.posix,
    );

    expect(
      (result as SkillsListRefused).refusal,
      isA<SkillsListUntrustedProject>(),
    );
  });
}
