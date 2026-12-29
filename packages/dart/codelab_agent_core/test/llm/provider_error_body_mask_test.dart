import 'dart:convert';

import 'package:codelab_agent_core/src/llm/providers/provider_error_log.dart';
import 'package:test/test.dart';

// Секреты собраны из частей, чтобы фикстуры не выглядели как настоящие токены
// для сканеров репозитория.
final _ghToken = 'ghp_${'a1B2c3D4e5' * 3}a1B2c3';
const _providerKey = 'sk-live-0123456789abcdefghij';

String _mask(String body, {List<String> secrets = const []}) =>
    maskProviderErrorBody(body, secrets).text;

void main() {
  group('maskProviderErrorBody — JSON', () {
    test('значения под секретными именами заменяются целиком', () {
      final masked = _mask(
        jsonEncode({
          'authorization': 'Bearer abcdefghijklmnop123',
          'x-api-key': {'nested': 'value'},
          'error': {'message': 'm'},
        }),
      );
      final json = jsonDecode(masked) as Map<String, Object?>;

      expect(json['authorization'], '<redacted>');
      expect(json['x-api-key'], '<redacted>');
      expect((json['error']! as Map)['message'], 'm');
    });

    test('точный секрет, токены и Bearer внутри строки metadata.raw', () {
      final raw = jsonEncode({
        'error': {
          'message': 'key $_providerKey token $_ghToken',
          'hint': 'Bearer abcdefghijklmnop123',
        },
      });
      final masked = _mask(
        jsonEncode({
          'error': {
            'message': 'echo $_providerKey',
            'metadata': {'raw': raw},
          },
        }),
        secrets: const [_providerKey],
      );

      expect(masked, isNot(contains(_providerKey)));
      expect(masked, isNot(contains(_ghToken)));
      expect(masked, isNot(contains('abcdefghijklmnop123')));
      expect(masked, contains('[REDACTED]'));
      expect(masked, contains('[REDACTED:github]'));
      expect(masked, contains('[REDACTED:bearer]'));
    });

    test('адрес без userinfo и секретных параметров, хост сохранён', () {
      final masked = _mask(
        jsonEncode({
          'error': {
            'message':
                'see https://user:pa55w0rd@proxy.test/v1?api_key=zzzzzzzz',
          },
        }),
      );

      expect(masked, isNot(contains('pa55w0rd')));
      expect(masked, isNot(contains('zzzzzzzz')));
      expect(masked, contains('proxy.test'));
    });

    test('ключ внутри JSON-строки metadata.raw под секретным именем', () {
      final masked = _mask(
        jsonEncode({
          'raw': jsonEncode({'api_key': 'plain-value-1', 'ok': 'fine'}),
        }),
      );

      expect(masked, isNot(contains('plain-value-1')));
      expect(masked, contains('fine'));
    });
  });

  group('maskProviderErrorBody — текст', () {
    test('переполнение участков заменяет всю строку', () {
      final many = List.generate(
        80,
        (i) => 'ghp_${i.toString().padLeft(2, '0') * 18}',
      ).join(' ');

      expect(_mask(many), '<redacted: too many secrets>');
    });

    test('управляющие символы нейтрализуются, \\n экранируется', () {
      final masked = _mask('bad\u001b[31m gateway\r\nlevel=error');

      expect(masked, isNot(contains('\u001b')));
      expect(masked, isNot(contains('\r')));
      expect(masked, isNot(contains('\n')));
      expect(masked, contains(r'\n'));
    });

    test('тело не подделывает строку лога: ни \\n, ни C1', () {
      final masked = _mask(
        'oops\n2026-12-01T00:00:00Z info session.end {}\u009b[2K',
      );

      expect(masked, isNot(contains('\n')));
      expect(masked, isNot(contains('\u009b')));
    });

    test('Bearer<NUL>токен: нормализация до маскирования', () {
      final masked = _mask('Bearer\u0000abcdefghijklmnop123 end');

      expect(masked, isNot(contains('abcdefghijklmnop123')));
    });

    test('усечённое тело: пары JSON с секретными именами', () {
      final masked = _mask(
        '{"error":{"message":"m"},"authorization":"Basic dXNlcjpwYXNzd29yZA==",'
        '"password":"hunter2hunter2","x-api-key":"k-1234567890abcd","ok":"fine",'
        '"token":"cut-off-without-quote',
      );

      for (final leaked in [
        'dXNlcjpwYXNzd29yZA',
        'hunter2hunter2',
        'k-1234567890abcd',
        'cut-off-without',
      ]) {
        expect(masked, isNot(contains(leaked)));
      }
      expect(masked, contains('fine'));
    });

    test('секрет в обёртке \${…} маскируется', () {
      final masked = _mask('key \${sk-ant-api03-abcdefghijklmnopqrstuvwx} end');

      expect(masked, isNot(contains('abcdefghijklmnopqrstuvwx')));
    });

    test('секрет в имени JSON-ключа', () {
      final masked = _mask(
        jsonEncode({_providerKey: 'v', 'plain': 'w'}),
        secrets: const [_providerKey],
      );

      expect(masked, isNot(contains(_providerKey)));
      expect(masked, contains('plain'));
    });

    test('Authorization: Bearer<NUL>токен — маркер bearer', () {
      final masked = _mask('Authorization: Bearer\u0000abcdefghijklmnop123');

      expect(masked, contains('Bearer [REDACTED:bearer]'));
      expect(masked, isNot(contains('abcdefghijklmnop123')));
    });

    test(r'${…}-обёртка: метка sk, значение скрыто', () {
      final masked = _mask('x \${sk-ant-0123456789abcdefghijklmn}');

      expect(masked, contains('[REDACTED:sk]'));
      expect(masked, isNot(contains('0123456789abcdefghijklmn')));
    });

    test('оборванное значение password: json-key', () {
      final masked = _mask(
        '{"error":{"message":"m","password":"hunter2hunter2hunt',
      );

      expect(masked, contains('"password":"[REDACTED:json-key]'));
      expect(masked, isNot(contains('hunter2')));
    });

    test('JSON-тело: управляющие символы в строке и ключе', () {
      final masked = _mask('{"error":{"message":"a\\u0085b","x\\u0007y":"z"}}');

      final json = jsonDecode(masked) as Map<String, Object?>;
      final error = json['error']! as Map<String, Object?>;
      expect(error['message'], 'a b');
      expect(error.keys, contains('x y'));
    });

    test('секрет в имени ключа по формату: [REDACTED:sk]', () {
      final masked = _mask(
        '{"error":{"sk-proj-0123456789abcdefghijklmn":"x"}}',
      );

      expect(masked, contains('[REDACTED:sk]'));
      expect(masked, isNot(contains('0123456789abcdefghijklmn')));
    });

    test('точный секрет заменяется на [REDACTED]', () {
      expect(
        _mask('boom $_providerKey end', secrets: const [_providerKey]),
        'boom [REDACTED] end',
      );
    });
  });

  group('maskProviderErrorBody — обрезка', () {
    test('до 2000 символов с «…» и признаком', () {
      final result = maskProviderErrorBody('x' * 5000, const []);

      expect(result.text, '${'x' * 2000}…');
      expect(result.truncated, isTrue);
      expect(maskProviderErrorBody('short', const []).truncated, isFalse);
    });

    test('суррогатная пара на границе не разрывается', () {
      final body = '${'x' * 1999}😀tail';
      final text = maskProviderErrorBody(body, const []).text;

      expect(text, '${'x' * 1999}…');
    });

    test('секрет на позиции 3990 не оставляет подстрок длиной 4+', () {
      final body = '${'.' * 3990}$_providerKey${'.' * 982}';
      expect(body.length, 5000);

      final result = maskProviderErrorBody(body, const [_providerKey]);

      expect(result.text.length, lessThanOrEqualTo(2001));
      expect(result.truncated, isTrue);
      for (var i = 0; i + 4 <= _providerKey.length; i++) {
        expect(result.text, isNot(contains(_providerKey.substring(i, i + 4))));
      }
    });

    test('секрет, разрезанный границей 2000, маскируется до обрезки', () {
      final body = '${'.' * 1990}$_providerKey${'.' * 100}';

      final text = _mask(body, secrets: const [_providerKey]);

      expect(text, isNot(contains('sk-live')));
      expect(text, contains('[REDACTED]'));
    });
  });

  test('повторное маскирование ничего не меняет', () {
    final body = jsonEncode({
      'authorization': 'Bearer abcdefghijklmnop123',
      'error': {
        'message':
            'k $_providerKey $_ghToken https://u:p@proxy.test/v1?api_key=zzzzzzzz',
      },
    });
    final once = _mask(body, secrets: const [_providerKey]);

    expect(_mask(once, secrets: const [_providerKey]), once);
    final plain = _mask(
      'a $_ghToken https://u:p@h.test/x?token=abcdefghij',
      secrets: const [_providerKey],
    );
    expect(_mask(plain, secrets: const [_providerKey]), plain);
  });
}
