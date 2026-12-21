import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

/// Домашняя область агента в форме хоста Windows (`C:\Users\x\.codelab`): ядро
/// работает с путями вида `/c/Users/x/.codelab`, поэтому загрузчик переводит
/// `home` и `userHome` сам. Без этого пользовательские шаблоны, навыки и агенты
/// получали `outside_root` (баг «outside_root» для `~/.codelab` на Windows).
///
/// Change `unify-host-paths`, задача 4.9; spec agent-configuration, сценарии
/// «Домашний каталог агента в форме хоста» и «Корни навыков и пути PERM-11 в
/// форме ядра»; D6 «Папка пользователя в адаптерах». Стиль хоста задан швом
/// `hostPaths: HostPaths.windows`, поэтому перевод проверяется на любой ОС;
/// чтение настоящего файла возможно только на Windows (диск `C:`).
void main() {
  // Окружение другого стиля (`posix`), чтобы перевод шёл именно по `hostPaths`
  // загрузчика, а не по стилю окружения (D6, 4.10: «из параметра конструктора»).
  LocalExecutionEnv posixEnv() =>
      LocalExecutionEnv(cwd: '/c/proj', hostPaths: HostPaths.posix);

  test(r'home C:\Users\x\.codelab and userHome C:\Users\x are translated into '
      'core paths by the hostPaths of the loader', () {
    final loader = ProjectFilesLoader(
      home: r'C:\Users\x\.codelab',
      userHome: r'C:\Users\x',
      local: posixEnv(),
      hostPaths: HostPaths.windows,
    );

    expect(loader.home, '/c/Users/x/.codelab');
    expect(loader.userHome, '/c/Users/x');
  });

  test(r'home \\server\share\.codelab is not read: the area is absent '
      '(fail-closed)', () {
    final loader = ProjectFilesLoader(
      home: r'\\server\share\.codelab',
      userHome: r'\\server\share',
      local: posixEnv(),
      hostPaths: HostPaths.windows,
    );

    expect(loader.home, isNull);
    expect(loader.userHome, isNull);
  });

  test(r'extra_roots C:\skills becomes /c/skills in the session roots, '
      'without unresolved_root', () async {
    final loader = ProjectFilesLoader(
      home: r'C:\Users\x\.codelab',
      userHome: r'C:\Users\x',
      local: posixEnv(),
      hostPaths: HostPaths.windows,
    );

    final files = await loader.loadSkills(
      SkillFilesQuery(
        cwd: '/c/proj',
        projectTrusted: true,
        extraRoots: const [r'C:\skills'],
        cancel: CancelToken.none,
      ),
    );

    expect(files.sessionRoots, contains('/c/skills'));
    expect(files.sessionRoots, isNot(contains(r'C:\skills')));
    expect(
      files.diagnostics.where((d) => d.code == 'unresolved_root'),
      isEmpty,
    );
  });

  test(
    r'agentConfigPathsFor: CODELAB_HOME C:\Users\x\.codelab gives core '
    'paths /c/Users/x/.codelab/…',
    // Файлы слоёв проекта строятся от каталога платформы
    // (`canonicalDirectory`), поэтому `C:\proj` как cwd на Linux не даёт
    // абсолютного пути стиля `windows`: кейс возможен только на Windows.
    skip: Platform.isWindows ? null : 'путь с диском есть только на Windows',
    () {
      final paths = agentConfigPathsFor(
        // `cwd` — строка хоста в стиле `windows`, а не путь ядра: на Windows
        // `/c/proj` дополнилась бы диском и тест прошёл бы случайно.
        cwd: r'C:\proj',
        environment: {
          'CODELAB_HOME': r'C:\Users\x\.codelab',
          'HOME': r'C:\Users\x',
        },
        skillExtraRoots: const [r'C:\skills'],
        hostPaths: HostPaths.windows,
      ).paths;

      expect(paths, contains('/c/Users/x/.codelab/config.yaml'));
      expect(paths, contains('/c/Users/x/.codelab/skills'));
      expect(paths, contains('/c/skills'));
    },
  );

  test(
    'a user prompt in a Windows-style home is read and not outside_root',
    () async {
      final tmp = Directory.systemTemp.createTempSync('win_home_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final base = tmp.resolveSymbolicLinksSync();
      final repo = '$base${Platform.pathSeparator}repo';
      final home = '$base${Platform.pathSeparator}home';
      Directory(repo).createSync(recursive: true);
      File(
          '$home${Platform.pathSeparator}prompts${Platform.pathSeparator}hi.md',
        )
        ..createSync(recursive: true)
        ..writeAsStringSync('Hello\n');
      final env = LocalExecutionEnv(cwd: base, hostPaths: HostPaths.windows);

      final files =
          await ProjectFilesLoader(
            home: home,
            local: env,
            hostPaths: HostPaths.windows,
          ).load(
            ProjectFilesQuery(
              cwd: LocalExecutionEnv(
                cwd: repo,
                hostPaths: HostPaths.windows,
              ).cwd,
              projectTrusted: false,
              contextMaxBytes: 0,
              cancel: CancelToken.none,
            ),
          );

      expect(files.diagnostics.where((d) => d.code == 'outside_root'), isEmpty);
      expect(files.templates.map((t) => t.path.split('/').last), ['hi.md']);
    },
    skip: Platform.isWindows ? null : 'путь с диском есть только на Windows',
  );
}
