import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

/// Домашняя область в формате хоста Windows (`C:\Users\x\.codelab`): ядро
/// работает с путями вида `/c/Users/x/.codelab`, поэтому загрузчик переводит
/// `home` сам. Без этого пользовательские шаблоны, навыки и агенты получали
/// `outside_root` (баг «outside_root» для `~/.codelab` на Windows).
void main() {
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

      final files =
          await ProjectFilesLoader(
            home: home,
            local: LocalExecutionEnv(cwd: base),
          ).load(
            ProjectFilesQuery(
              cwd: LocalExecutionEnv(cwd: repo).cwd,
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
