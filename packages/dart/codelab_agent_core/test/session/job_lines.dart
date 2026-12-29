import 'dart:convert';

import 'journal_lines.dart' show at;

/// Строка журнала `job` для тестов записей и восстановления (`agent-sessions`
/// «Записи job фоновых команд»; §17.9.10, design.md change
/// `add-background-jobs`, D13).
///
/// Почему отдельный файл, а не `journal_lines.dart`: форма записи `job`
/// определена только таблицей §17.9.10 (типа `JobRecord` ещё нет, итерация 2),
/// поэтому тесты собирают её на уровне JSON, и менять придётся одно место.
///
/// [recovery] — исход восстановления (`killed`, `left`, `gone`, `unknown`),
/// только у `status: interrupted` (D13.4, D13.6). [ownerPid] — pid процесса
/// агента-владельца задачи или её уведомления (D13.8, задача 2.4a).
/// [pidConfirmed] — `true` у `interrupted` с `left`: время старта процесса
/// подтверждено пробой, и уведомление называет `pid` (D13.4, Q17).
///
/// Как использовать: поля без значения (`null`) в строку не попадают; время
/// записи фиксировано ([at]), `startedAt` по умолчанию — `2026-10-21T08:02:00Z`.
String jobLine(
  String id,
  String? parent, {
  required String jobId,
  required String status,
  String toolCallId = 'c1',
  String command = 'npm run dev',
  String cwd = '/proj',
  String kind = 'local',
  int? pid = 4242,
  String? procStart = '2026-10-21T08:02:00Z',
  String? host = 'host-a',
  int? ownerPid,
  String? terminalId,
  int? exitCode,
  String? signal,
  String? killedBy,
  String? recovery,
  bool? notice,
  bool? pidConfirmed,
  String? endedAt,
  String startedAt = '2026-10-21T08:02:00.000Z',
  int maxDurationMs = 28800000,
}) => jsonEncode({
  'type': 'job',
  'id': id,
  'parentId': parent,
  'timestamp': at,
  'jobId': jobId,
  'toolCallId': toolCallId,
  'command': command,
  'cwd': cwd,
  'kind': kind,
  'status': status,
  'exitCode': ?exitCode,
  'signal': ?signal,
  'killedBy': ?killedBy,
  'recovery': ?recovery,
  'notice': ?notice,
  'pidConfirmed': ?pidConfirmed,
  'pid': ?pid,
  'procStart': ?procStart,
  'host': ?host,
  'ownerPid': ?ownerPid,
  'terminalId': ?terminalId,
  'startedAt': startedAt,
  'endedAt': ?endedAt,
  'maxDurationMs': maxDurationMs,
});

/// Разобранные записи `type: "job"` из текста журнала по порядку.
List<Map<String, Object?>> jobLinesOf(String journalText) => [
  for (final line in const LineSplitter().convert(journalText))
    if (line.isNotEmpty &&
        (jsonDecode(line) as Map<String, Object?>)['type'] == 'job')
      jsonDecode(line) as Map<String, Object?>,
];
