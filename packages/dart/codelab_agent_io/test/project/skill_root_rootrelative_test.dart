import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

/// Корень навыков «от корня текущего диска» (`/c/skills`, `\foo`) на Windows:
/// `HostPaths.toCore` отказывает `rootRelative`, и ни PERM-11, ни чтение не
/// должны раскрыть строку от текущего диска средствами ОС (`C:\c\skills`) и
/// защитить или прочитать не тот путь (change `unify-host-paths`, D6, 4.13).
void main() {
  const env = {'CODELAB_HOME': r'C:\Users\x\.codelab', 'HOME': r'C:\Users\x'};

  for (final raw in ['/c/skills', r'\foo', '/foo']) {
    test('agentConfigPathsFor: extra_roots $raw — ConfigUsageException', () {
      expect(
        () => agentConfigPathsFor(
          cwd: '/c/proj',
          environment: env,
          skillExtraRoots: [raw],
          hostPaths: HostPaths.windows,
        ),
        throwsA(
          isA<ConfigUsageException>().having(
            (e) => e.source,
            'source',
            'skills.extra_roots',
          ),
        ),
      );
    });

    test('loader: extra_roots $raw — unresolved_root, корень не читается и '
        'не раскрывается от диска ОС', () async {
      final loader = ProjectFilesLoader(
        home: r'C:\Users\x\.codelab',
        userHome: r'C:\Users\x',
        local: LocalExecutionEnv(cwd: '/c/proj', hostPaths: HostPaths.posix),
        hostPaths: HostPaths.windows,
      );

      final files = await loader.loadSkills(
        SkillFilesQuery(
          cwd: '/c/proj',
          projectTrusted: true,
          extraRoots: [raw],
          cancel: CancelToken.none,
        ),
      );

      expect(
        files.diagnostics.where((d) => d.code == 'unresolved_root'),
        isNotEmpty,
      );
      expect(files.skills, isEmpty);
      // Строка как записана, а не результат `canonicalPath` от диска ОС.
      expect(files.sessionRoots, isNot(contains('/c/c/skills')));
      expect(files.sessionRoots, isNot(contains('/c/foo')));
    });
  }
}
