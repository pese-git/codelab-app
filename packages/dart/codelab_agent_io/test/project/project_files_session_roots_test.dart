import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

/// Корни навыков сессии с непредставимым элементом (spec agent-configuration,
/// сценарий «Непредставимый корень навыков сессии»; design.md change
/// `unify-host-paths`, D6 «Ошибка `realpath`»; задача 3.6к).
///
/// Почему: `ProjectFilesLoader.loadSkills` считает `SkillFiles.sessionRoots` —
/// корни, которые политика сессии защищает PERM-11. Исключение из-за одного
/// элемента `skills.extra_roots` (`C:\skills\nul`) рантайм превратил бы в
/// сессию без корней навыков, то есть без защиты (fail-open). Элемент идёт в
/// список как есть с предупреждением `unresolved_root`.
///
/// Идёт на любой ОС: стиль — `HostPaths.windows` окружения загрузчика.
void main() {
  test(r'extra_roots C:\skills\nul: no exception, project roots kept, the '
      'entry as is, unresolved_root warning', () async {
    final loader = ProjectFilesLoader(
      home: null,
      local: LocalExecutionEnv(cwd: '/c/proj', hostPaths: HostPaths.windows),
    );

    final files = await loader.loadSkills(
      SkillFilesQuery(
        cwd: '/c/proj',
        projectTrusted: true,
        extraRoots: const [r'C:\skills\nul'],
        cancel: CancelToken.none,
      ),
    );

    expect(
      files.sessionRoots,
      containsAll([
        '/c/proj/.codelab/skills',
        '/c/proj/.agents/skills',
        r'C:\skills\nul',
      ]),
    );
    expect(
      files.diagnostics.where(
        (d) =>
            d.code == 'unresolved_root' && d.level == DiagnosticLevel.warning,
      ),
      isNotEmpty,
    );
  });
}
