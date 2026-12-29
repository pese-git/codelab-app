import 'dart:convert';

import 'package:codelab_client_acp/codelab_client_acp.dart';

/// Уведомление агента `_codelab/background/output`, разобранное и проверенное.
///
/// Почему: данные агента — недоверенный ввод (design.md change
/// `stream-background-job-output`, D18): форму, размер и типы проверяет одна
/// реализация, `codelab_client_acp` только маршрутизирует сырые `params`.
sealed class BackgroundEvent {
  const BackgroundEvent({required this.sessionId, required this.jobId});

  final String sessionId;
  final String jobId;
}

/// Кусок вывода: [text] начинается с байта [offset] (UTF-8) вывода задачи.
final class BackgroundOutputEvent extends BackgroundEvent {
  const BackgroundOutputEvent({
    required super.sessionId,
    required super.jobId,
    required this.offset,
    required this.text,
    required this.bytes,
  });

  final int offset;
  final String text;

  /// Длина [text] в байтах UTF-8.
  final int bytes;
}

/// Итог задачи (`_codelab/background/exit`).
final class BackgroundExitEvent extends BackgroundEvent {
  const BackgroundExitEvent({
    required super.sessionId,
    required super.jobId,
    required this.state,
    this.exitCode,
    this.signal,
    this.killedBy,
    this.outputBytes,
  });

  final String state;
  final int? exitCode;
  final String? signal;
  final String? killedBy;

  /// Полный объём вывода по данным агента; `null` — не прислан.
  final int? outputBytes;
}

/// Разбор `params` уведомлений `_codelab/background/*` (D14, D17, D18).
///
/// Для чего: `ClientWorkspace` вызывает [decode] для каждого уведомления,
/// принятого ядром клиента после согласования. Неверная форма — `null` и
/// короткий код причины (без текста вывода, `AGENTS.md` §16). Неизвестные
/// поля игнорируются (forward compatibility).
///
/// Как использовать: `decode(method, params, onReject: ...)`; `method` —
/// `backgroundOutputNotificationMethod` или `backgroundExitNotificationMethod`
/// из `codelab_client_acp`.
final class BackgroundEventDecoder {
  const BackgroundEventDecoder();

  /// Предел `text` одного уведомления в байтах UTF-8 (D14, D18).
  static const maxTextBytes = 64 * 1024;

  BackgroundEvent? decode(
    String method,
    Map<String, Object?> params, {
    required void Function(String reason) onReject,
  }) {
    final sessionId = params['sessionId'];
    if (sessionId is! String || sessionId.isEmpty) {
      onReject('missing_session_id');
      return null;
    }
    final jobId = params['jobId'];
    if (jobId is! String || jobId.isEmpty) {
      onReject('missing_job_id');
      return null;
    }
    if (method == backgroundOutputNotificationMethod) {
      final offset = params['offset'];
      if (offset is! int || offset < 0) {
        onReject('bad_offset');
        return null;
      }
      final text = params['text'];
      if (text is! String) {
        onReject('bad_text');
        return null;
      }
      // Длина в байтах не меньше длины в кодовых единицах: большие строки
      // отсекаются без кодирования.
      if (text.length > maxTextBytes) {
        onReject('text_too_large');
        return null;
      }
      final bytes = utf8.encode(text).length;
      if (bytes > maxTextBytes) {
        onReject('text_too_large');
        return null;
      }
      return BackgroundOutputEvent(
        sessionId: sessionId,
        jobId: jobId,
        offset: offset,
        text: text,
        bytes: bytes,
      );
    }
    if (method == backgroundExitNotificationMethod) {
      final state = params['state'];
      if (state is! String || state.isEmpty) {
        onReject('bad_state');
        return null;
      }
      final exitCode = params['exitCode'];
      final signal = params['signal'];
      final killedBy = params['killedBy'];
      final outputBytes = params['outputBytes'];
      return BackgroundExitEvent(
        sessionId: sessionId,
        jobId: jobId,
        state: state,
        exitCode: exitCode is int ? exitCode : null,
        signal: signal is String ? signal : null,
        killedBy: killedBy is String ? killedBy : null,
        outputBytes: outputBytes is int && outputBytes >= 0
            ? outputBytes
            : null,
      );
    }
    onReject('unknown_method');
    return null;
  }
}
