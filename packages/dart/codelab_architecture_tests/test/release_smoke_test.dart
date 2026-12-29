// Тесты дымовой проверки агента `tool/release/smoke_agent.dart`: требование
// `release-pipeline` «Артефакты выпуска» (`codelab-agent serve --stdio`
// отвечает на `initialize` версией выпуска; change
// `harden-ci-and-add-release-pipeline`, D12, задача 2.7).
//
// Почему тест: джоб `build-cli` не загрузит артефакт, если проверка ошибочно
// пропускает неверную версию или молчащий агент. Вместо настоящего агента —
// маленький Dart-скрипт во временном каталоге, который играет его роль.
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../../tool/release/smoke_agent.dart';

/// Исполняемый `dart` для фальшивого агента.
///
/// Почему не всегда `Platform.resolvedExecutable`: `melos run test` гоняет
/// и чистые Dart-пакеты через `flutter test`, и тогда это `flutter_tester`,
/// а не `dart`: он не умеет запускать скрипт, и агент «молчит» (падение в CI
/// PR #598). В этом случае берём `dart` из PATH (в CI его ставит setup-dart).
String dartExecutable() {
  final exe = Platform.resolvedExecutable;
  final name = p.basenameWithoutExtension(exe);
  return name == 'dart' ? exe : 'dart';
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('release_smoke_');
    addTearDown(() => tmp.deleteSync(recursive: true));
  });

  /// Фальшивый агент: читает строку `initialize` и отвечает [reply]
  /// (`null` — молчит до закрытия stdin).
  List<String> fakeAgent(String? reply) {
    final script = File(p.join(tmp.path, 'fake_agent.dart'))
      ..writeAsStringSync('''
import 'dart:convert';
import 'dart:io';

Future<void> main() async {
  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    final reply = ${reply == null ? 'null' : "r'''$reply'''"};
    if (reply != null) stdout.writeln(reply);
  }
}
''');
    return [dartExecutable(), script.path];
  }

  /// Фальшивый агент, как настоящий, не стартует без модели в конфиге:
  /// читает `CODELAB_HOME/config.yaml` и без секции `models:` пишет ошибку
  /// в stderr и выходит, не ответив на `initialize`. Файл при ответе
  /// сохраняется в [seen], потому что смоук удаляет каталог после запуска.
  List<String> configRequiringAgent(String reply, File seen) {
    final script = File(p.join(tmp.path, 'config_agent.dart'))
      ..writeAsStringSync('''
import 'dart:io';

Future<void> main() async {
  final home = Platform.environment['CODELAB_HOME'];
  final file = home == null ? null : File('\$home/config.yaml');
  final text = file != null && file.existsSync() ? file.readAsStringSync() : '';
  if (!text.contains('models:')) {
    stderr.writeln('no model is configured');
    exit(1);
  }
  File(r'${seen.path}').writeAsStringSync(text);
  stdout.writeln(r'$reply');
  await stdin.drain<void>();
}
''');
    return [dartExecutable(), script.path];
  }

  const ok =
      '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,'
      '"agentInfo":{"name":"codelab-agent","version":"0.2.0"}}}';

  test('версия агента совпадает — ошибки нет', () async {
    expect(await smokeAgent(fakeAgent(ok), '0.2.0'), isNull);
  });

  test('версия расходится — ошибка называет обе версии', () async {
    final error = await smokeAgent(fakeAgent(ok), '0.3.0');
    expect(error, allOf(contains('0.2.0'), contains('0.3.0')));
  });

  test('ответ без agentInfo — ошибка', () async {
    final error = await smokeAgent(
      fakeAgent('{"jsonrpc":"2.0","id":1,"result":{}}'),
      '0.2.0',
    );
    expect(error, contains('agentInfo'));
  });

  test('агент молчит — ошибка по таймауту', () async {
    final error = await smokeAgent(
      fakeAgent(null),
      '0.2.0',
      timeout: const Duration(seconds: 2),
    );
    expect(error, contains('initialize'));
  });

  test('бинарь не запускается — ошибка, а не исключение', () async {
    final error = await smokeAgent([p.join(tmp.path, 'нет-такого')], '0.2.0');
    expect(error, isNotNull);
  });

  test('агенту передаётся минимальная конфигурация во временном CODELAB_HOME '
      '(провайдер с одной моделью, без ключа)', () async {
    final seen = File(p.join(tmp.path, 'seen.yaml'));
    expect(await smokeAgent(configRequiringAgent(ok, seen), '0.2.0'), isNull);
    final text = seen.readAsStringSync();
    expect(text, contains('default_model'));
    expect(text, contains('providers:'));
    expect(text, isNot(contains('api_key')));
  });

  test(
    'конфигурация собирается заново и каталог удаляется после запуска',
    () async {
      // Считаем только каталоги смоука: в общем temp параллельные тесты
      // создают свои каталоги, и сравнение общего числа записей флакало
      // (падение CI на develop после #601).
      int smokeDirs() => Directory.systemTemp
          .listSync()
          .where((e) => p.basename(e.path).startsWith('codelab_smoke_'))
          .length;
      final seen = File(p.join(tmp.path, 'seen.yaml'));
      final before = smokeDirs();
      await smokeAgent(configRequiringAgent(ok, seen), '0.2.0');
      expect(smokeDirs(), lessThanOrEqualTo(before));
    },
  );
}
