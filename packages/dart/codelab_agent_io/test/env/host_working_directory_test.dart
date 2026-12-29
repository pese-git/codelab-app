import 'package:codelab_agent_core/codelab_agent_core.dart' show HostPaths;
import 'package:codelab_agent_io/src/env/host_process.dart'
    show hostWorkingDirectory;
import 'package:test/test.dart';

/// Перевод `cwd` запроса `terminal/create` в каталог запуска (change
/// `show-embedded-exec-output`, задача 1.14; embedded-agent «Запуск процесса
/// хоста для клиента», сценарий «Непредставимый cwd»; design.md D4).
///
/// Почему: `cwd` приходит в проводной форме пути ОС (`C:\proj`), а не пути
/// ядра (`/c/proj`); функция проверяет форму fail-closed: `toCore`, затем
/// `toHost`. Чистая функция — проверяется без процессов, оба стиля на любой
/// ОС.
///
/// Красный до реализации 1.15: `hostWorkingDirectory` ещё нет.
void main() {
  group('POSIX', () {
    String? cwd(String path) => hostWorkingDirectory(path, HostPaths.posix);

    test('an absolute path is kept', () => expect(cwd('/tmp/x'), '/tmp/x'));

    test('a relative path is refused', () => expect(cwd('rel/x'), isNull));
  });

  group('Windows', () {
    String? cwd(String path) => hostWorkingDirectory(path, HostPaths.windows);

    test('a drive path is kept', () => expect(cwd(r'C:\proj'), r'C:\proj'));

    test(
      'a drive path with slashes and a lowercase letter is normalised',
      () => expect(cwd('c:/proj/a'), r'C:\proj\a'),
    );

    test(
      'a core path is not an OS path: refused',
      () => expect(cwd('/c/proj'), isNull),
    );

    test('a UNC path is refused', () => expect(cwd(r'\\srv\share'), isNull));

    test('a device path is refused', () => expect(cwd(r'\\?\C:\x'), isNull));

    test(
      'a reserved device name is refused',
      () => expect(cwd(r'C:\proj\nul.txt'), isNull),
    );
  });
}
