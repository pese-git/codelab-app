/// Маскирование и запись в лог HTTP-ошибок провайдера (design.md change
/// `log-provider-error-body`, D2–D7, D9; `agent-core-architecture` §12.3,
/// §12.4.2).
///
/// Почему: на ответ шлюза вроде `400 Provider returned error` настоящая
/// причина лежит в теле (`error.metadata.raw`), а ядро её нигде не
/// сохраняло — ошибку нельзя было диагностировать (`AGENTS.md` §16).
///
/// Для чего: одна внутренняя точка маскирования ([maskProviderErrorBody],
/// [maskReasonText]) и одна точка записи ([ProviderErrorLog]). Новых
/// шаблонов секретов здесь нет: используются `redactSecrets`, `maskUrl`,
/// `isSecretLikeName` и `maskInlineSecretSpans` (PKG: распознавание секретов
/// живёт только в `inline_secrets.dart`).
///
/// Как использовать: адаптеры создают [ProviderErrorLog] после получения
/// ответа и передают его в `acceptEventStream` и `failStreamError`
/// (`http_support.dart`). Библиотека внутренняя, в барель не экспортируется.
library;

import 'dart:convert';

import '../../config/inline_secrets.dart';
import '../../config/mask_url.dart';
import '../../config/secret_name_rule.dart';
import '../../util/logger.dart';
import '../errors.dart';
import '../model_ref.dart';
import '../provider_config.dart';
import 'provider_http_exception.dart' show maxErrorBodyLength, redactSecrets;

/// Предел причины в `errorMessage` (D9).
const reasonLimit = 500;

/// Предел причины из текстового `raw` (D9): первая строка не длиннее.
const textReasonLimit = 200;

/// Идентификатор из ответа провайдера: пробел допускается ради имён вроде
/// `Google AI Studio`; перевода строки, кавычек и `=` нет, поэтому значение
/// не может быть текстом или присваиванием секрета (D2).
final _identifier = RegExp(r'^[A-Za-z0-9][A-Za-z0-9 ._:/-]{0,63}$');

final _requestId = RegExp(r'^[A-Za-z0-9._:-]{1,128}$');

final _mediaType = RegExp(
  r'^[a-z0-9][a-z0-9!#$&^_.+-]*/[a-z0-9][a-z0-9!#$&^_.+-]*$',
);

final _url = RegExp(r'https?://\S+');

/// Символы, которыми адрес в тексте обычно не заканчивается.
const _urlTail = '"\')]}>,.;:';

/// Управляющие символы C0 и C1, кроме `\n` и `\t`.
final _control = RegExp(r'[\x00-\x08\x0B-\x1F\x7F-\x9F]');
final _anyControl = RegExp(r'[\x00-\x1F\x7F-\x9F]');

/// Результат маскирования тела: [text] уже обрезан до 2000 символов.
typedef MaskedBody = ({String text, bool truncated});

/// Значение [value], если оно проходит формат идентификатора D2 и не похоже
/// на секрет.
///
/// Почему проверка секрета: формат допускает `sk-proj-…` и подобные строки,
/// а провайдер (или его подмена) может вернуть ключ в `provider_name` или
/// `code`; такое значение опускается, как и неверный формат (fail closed).
/// Секретом считается совпадение с `literalSecretTag` или точное значение из
/// [secrets] (`ProviderConfig.secrets`).
String? safeIdentifier(Object? value, [Iterable<String> secrets = const []]) {
  final text = switch (value) {
    final String s => s,
    final int i => '$i',
    _ => null,
  };
  if (text == null || !_identifier.hasMatch(text)) {
    return null;
  }
  return _looksSecret(text, secrets) ? null : text;
}

bool _looksSecret(String text, Iterable<String> secrets) =>
    literalSecretTag(text) != null ||
    secrets.any((secret) => secret.isNotEmpty && text.contains(secret));

/// Маскирует тело ответа провайдера для записи в лог (D4).
///
/// Порядок: управляющие символы — пробел, затем маскирование, затем
/// экранирование `\n` и обрезка. Нормализация идёт ДО маскирования: иначе
/// `Bearer\u0000token` не распознался бы, а после замены на пробел стал бы
/// открытым. JSON — обход дерева, значения под секретными ключами и сами
/// секретные ключи заменяются, строки проходят текстовые шаги; иначе
/// текстовые шаги ко всему телу. Обрезка до 2000 символов — после
/// маскирования: секрет на границе чтения (≈4000) найден целиком, а его
/// разрезанный хвост за пределом записи не остаётся.
///
/// Перевод строки в тексте экранируется (`\n`), чтобы тело не подделывало
/// строки лога: `StderrLogSink` пишет `record.toString()` без редакции.
///
/// [secrets] — точные значения `ProviderConfig.secrets`.
MaskedBody maskProviderErrorBody(String body, Iterable<String> secrets) {
  String masked;
  final Object? json = _tryDecode(body);
  if (json is Map<String, Object?> || json is List<Object?>) {
    masked = redactSecrets(jsonEncode(_maskTree(json, secrets)), secrets);
  } else {
    masked = _maskText(_neutralize(body), secrets).replaceAll('\n', r'\n');
  }
  return _cut(masked, maxErrorBodyLength);
}

/// Причина ошибки для `errorMessage` (D9): управляющие символы и переводы
/// строк — пробел, пробелы сводятся, затем шаги маскирования (а)–(в), и
/// только потом обрезка до [limit]. Так секрет, пересекающий предел, не
/// остаётся префиксом. [ellipsis] — добавлять `…` при обрезке (у причины из
/// текстового `raw` предел 200 строгий, без суффикса).
String maskReasonText(
  String reason,
  Iterable<String> secrets, {
  int limit = reasonLimit,
  bool ellipsis = true,
}) {
  final normalized = reason
      .replaceAll(_anyControl, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final masked = _maskText(normalized, secrets);
  return ellipsis ? _cut(masked, limit).text : _firstChars(masked, limit);
}

/// Управляющие символы, кроме `\n` и `\t`, — пробел (шаг (г) D4; пробел, а не
/// `U+FFFD`, чтобы шаблоны вроде `Bearer <токен>` по-прежнему видели
/// границу слов).
String _neutralize(String text) => text.replaceAll(_control, ' ');

Object? _tryDecode(String body) {
  try {
    return jsonDecode(body);
  } on FormatException {
    return null;
  }
}

Object? _maskTree(Object? node, Iterable<String> secrets) {
  switch (node) {
    case final Map<String, Object?> map:
      return {
        // Имя ключа тоже может нести секрет: оно проходит текстовые шаги.
        for (final MapEntry(:key, :value) in map.entries)
          _maskText(_neutralize(key), secrets): isSecretLikeName(key)
              ? redactedMask
              : _maskTree(value, secrets),
      };
    case final List<Object?> list:
      return [for (final item in list) _maskTree(item, secrets)];
    case String text:
      // `metadata.raw` — строка с вложенным JSON: ключи внутри неё тоже
      // могут быть секретными, поэтому вложенный объект обходится как дерево.
      text = _neutralize(text);
      final trimmed = text.trimLeft();
      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        final inner = _tryDecode(text);
        if (inner is Map<String, Object?> || inner is List<Object?>) {
          return jsonEncode(_maskTree(inner, secrets));
        }
      }
      return _maskText(text, secrets);
    default:
      return node;
  }
}

/// Шаги (а)–(в) D4: точные секреты, адреса, участки по таблице §12.4.
/// Адреса — до шаблонов: иначе шаблон «URL с паролем» съел бы часть
/// авторитета, и хост, по которому видна причина, потерялся бы.
String _maskText(String text, Iterable<String> secrets) {
  final result = redactSecrets(text, secrets).replaceAllMapped(_url, (m) {
    final match = m.group(0)!;
    var end = match.length;
    while (end > 0 && _urlTail.contains(match[end - 1])) {
      end--;
    }
    return '${maskUrl(match.substring(0, end))}${match.substring(end)}';
  });
  return maskInlineSecretSpans(result);
}

/// Обрезка по [limit] кодовым единицам без разрыва суррогатной пары.
MaskedBody _cut(String text, int limit) {
  if (text.length <= limit) {
    return (text: text, truncated: false);
  }
  var end = limit;
  final last = text.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) {
    end--;
  }
  return (text: '${text.substring(0, end)}…', truncated: true);
}

/// Первые [limit] кодовых единиц без разрыва суррогатной пары и без `…`.
String _firstChars(String text, int limit) {
  if (text.length <= limit) {
    return text;
  }
  final last = text.codeUnitAt(limit - 1);
  return text.substring(
    0,
    last >= 0xD800 && last <= 0xDBFF ? limit - 1 : limit,
  );
}

/// Причина ошибки из `metadata.raw` (D9): текст и предел его длины.
///
/// JSON-значение (Map, массив с Map первым элементом, строка, начинающаяся с
/// `{` или `[`): строка по путям `error.message`, `message`, строковое
/// `error`, предел [reasonLimit]. Строка, похожая на JSON, но не
/// разобравшаяся (усечённая, с управляющим символом), даёт `null`: сырой
/// текст не берётся (fail closed). Прочий текстовый `raw` — первая непустая
/// строка, предел [textReasonLimit]. Обрезка и маскирование — в
/// [maskReasonText], в таком порядке: маскирование всей строки, потом предел.
///
/// Остальные поля `raw` (`param`, `details`, вложенные массивы) не
/// возвращаются никогда: в видимый текст идёт только сообщение (D5).
({String text, int limit})? extractReason(Object? raw) {
  var node = raw;
  if (node is String) {
    final trimmed = node.trim();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      node = _tryDecode(trimmed);
    } else {
      for (final line in node.split(RegExp(r'[\r\n]+'))) {
        if (line.trim().isNotEmpty) {
          return (text: line, limit: textReasonLimit);
        }
      }
      return null;
    }
  }
  if (node is List<Object?>) {
    node = node.whereType<Map<String, Object?>>().firstOrNull;
  }
  if (node is! Map<String, Object?>) {
    return null;
  }
  final error = node['error'];
  final text = error is Map<String, Object?> && error['message'] is String
      ? error['message']! as String
      : node['message'] is String
      ? node['message']! as String
      : error is String
      ? error
      : null;
  return text == null ? null : (text: text, limit: reasonLimit);
}

/// Запись `llm.provider_error` и `llm.provider_error.body` одного ответа
/// провайдера (D2, D3, D7).
///
/// Почему отдельный объект: запись нужна из трёх мест (`acceptEventStream`,
/// ошибка внутри потока в обоих адаптерах), и всем нужны одни и те же
/// логгер, модель, поля корреляции и признак режима.
///
/// Как использовать: адаптер создаёт один объект на попытку после получения
/// ответа ([responseHeaders] — заголовки ответа) и передаёт его общим
/// функциям `http_support.dart`. Запись пишется до `state.fail`
/// синхронно, на уже прочитанном теле, без таймеров и подписок.
final class ProviderErrorLog {
  const ProviderErrorLog({
    required this.logger,
    required this.config,
    required this.model,
    required this.logBodies,
    this.logFields = const {},
    this.responseHeaders = const {},
  });

  final Logger logger;
  final ProviderConfig config;
  final ModelRef model;

  /// Режим диагностики (`CoreLlmServices.logProviderErrorBodies`, D3).
  final bool logBodies;

  /// `LlmContext.logFields` (D6): `session_id`, `step`.
  final Map<String, Object?> logFields;

  /// Заголовки ответа в нижнем регистре, как отдаёт `package:http`.
  final Map<String, String> responseHeaders;

  /// Пишет `llm.provider_error`, а в режиме — `llm.provider_error.body`.
  ///
  /// [error] — объект ошибки (из него берутся код, тип и `upstream`),
  /// [body] — тело HTTP-ответа или JSON события потока. [source] — `http`
  /// или `stream`; [readTruncated] — чтение тела остановилось на пределе.
  void write({
    required String source,
    required int status,
    required LlmErrorClass errorClass,
    required String body,
    String? contentType,
    Map<String, Object?>? error,
    bool readTruncated = false,
  }) {
    final upstream = upstreamOf(error, config.secrets);
    final code = safeIdentifier(error?['code'], config.secrets) == null
        ? null
        : error!['code'];
    final type = safeIdentifier(error?['type'], config.secrets);
    final requestId = _requestIdOf(responseHeaders, config.secrets);
    final medium = _mediaTypeOf(contentType ?? responseHeaders['content-type']);
    final common = <String, Object?>{
      ...logFields,
      'source': source,
      'provider': config.name,
      'model': model.id,
      'http_status': status,
    };
    logger.log(
      LogLevel.warning,
      'llm.provider_error',
      fields: {
        ...common,
        'error_class': errorClass.name,
        'content_type': ?medium,
        'body_chars': body.length,
        if (readTruncated) 'body_truncated': true,
        'provider_error_code': ?code,
        'provider_error_type': ?type,
        'upstream_provider': ?upstream,
        'provider_request_id': ?requestId,
      },
    );
    if (logBodies) {
      final masked = maskProviderErrorBody(body, config.secrets);
      logger.log(
        LogLevel.info,
        'llm.provider_error.body',
        fields: {
          ...common,
          'body': masked.text,
          'body_truncated': masked.truncated || readTruncated,
        },
      );
    }
  }
}

/// `error.metadata.provider_name` проверенного формата, не похожее на секрет
/// (D2, D9; [safeIdentifier]).
String? upstreamOf(
  Map<String, Object?>? error, [
  Iterable<String> secrets = const [],
]) {
  final metadata = error?['metadata'];
  return metadata is Map<String, Object?>
      ? safeIdentifier(metadata['provider_name'], secrets)
      : null;
}

String? _requestIdOf(Map<String, String> headers, Iterable<String> secrets) {
  for (final name in const ['x-request-id', 'request-id']) {
    final value = headers[name];
    if (value != null &&
        _requestId.hasMatch(value) &&
        !_looksSecret(value, secrets)) {
      return value;
    }
  }
  return null;
}

String? _mediaTypeOf(String? header) {
  if (header == null) {
    return null;
  }
  final medium = header.split(';').first.trim().toLowerCase();
  return medium.length <= 64 && _mediaType.hasMatch(medium) ? medium : null;
}
