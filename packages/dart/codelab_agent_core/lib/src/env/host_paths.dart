/// Граница «путь хоста ↔ путь ядра» (`agent-core-architecture` §4.4.1;
/// design.md change `unify-host-paths`, D1–D4).
///
/// Почему: ядро работает только с POSIX-путями (`/c/proj`), а ОС хоста даёт и
/// принимает свои (`C:\proj`). Пока место перевода не определено, каждый вход
/// решал это сам, и containment (`BoundedEnv`, `normalizePath`, `isInside`
/// сравнивают строки по сегментам `/`) мог обойти путь, который Win32 понимает
/// иначе, чем ядро.
///
/// Для чего: единственный владелец правила перевода в обе стороны. Всё, что не
/// переводится однозначно (UNC, пространства имён устройств, путь от корня
/// диска, `C:demo`, сегменты с `:`, завершающей точкой, зарезервированными
/// именами), отклоняется значением до обращения к диску — fail-closed.
///
/// Как использовать: вызывают только границы (ACP-сервер, адаптеры
/// `codelab_agent_io`, мосты и хосты); цикл, инструменты, `BoundedEnv` и
/// журналы `HostPaths` не вызывают (D1). Вариант выбирает хост явно, ядро ОС не
/// угадывает (PKG-6): [HostPaths.windows] или [HostPaths.posix]. Один
/// экземпляр на хост передаётся во все места явно (D7).
///
/// Импорт `package:path` разрешён только этому файлу и только явными
/// контекстами `show posix, windows, Context` (PKG-2, правило сторожа,
/// D2): верхнеуровневые `p.join`/`p.normalize` берут стиль из ОС процесса и
/// на Windows VM дали бы `\` в путях ядра.
library;

import 'package:path/path.dart' as p show posix, windows, Context;

import '../util/posix_path.dart';
import '../util/result.dart';

/// Причина отказа перевода пути хоста в путь ядра (D3). Порядок значений —
/// порядок проверок таблицы.
enum HostPathRejection {
  /// Пустая строка.
  empty,

  /// Строка содержит U+0000: нижние слои обрежут путь.
  nul,

  /// Путь без корня: `demo`, `.\demo`, `Ä:\x`; на POSIX — не начинается с `/`.
  notAbsolute,

  /// Буква диска без разделителя: `C:demo`, `C:`.
  driveRelative,

  /// Путь от корня текущего диска: `\foo`, `/foo`, `/c/proj`, `\??\C:\x`.
  rootRelative,

  /// UNC: `\\server\share\x` (решение Q1: не поддерживается).
  unc,

  /// Пространство имён устройств: `\\?\…`, `\\.\…`, `//?/…`.
  device,

  /// Сегмент, который Win32 читает иначе, чем ядро (D3).
  invalidSegment,
}

/// Причина отказа словами для сообщения пользователю, без пути (D6 «Тексты
/// причин отказа», D10).
///
/// Почему в ядре: сообщение нужно и серверу ACP (`-32602` для `cwd`), и
/// адаптерам `codelab_agent_io` (stderr бинаря, проблема открывателя, папка
/// пользователя); `codelab_agent_acp` от `codelab_agent_io` не зависит, и две
/// копии `switch` разошлись бы при первой правке.
///
/// Как использовать: вызывающий добавляет свой префикс
/// (`the working directory is not supported: <текст>`); путь в строку не
/// попадает — она уходит в stderr, логи и баннер.
String hostPathRejectionText(HostPathRejection reason) => switch (reason) {
  HostPathRejection.unc || HostPathRejection.device => 'UNC and device paths',
  HostPathRejection.invalidSegment => 'invalid Windows path segment',
  _ => 'not an absolute path',
};

/// Отказ перевода: причина и исходная строка (для диагностики; в логи путь не
/// пишется, D10).
final class HostPathError {
  const HostPathError(this.reason, this.path);

  final HostPathRejection reason;
  final String path;

  @override
  String toString() => 'HostPathError(${reason.name})';
}

/// Правила перевода путей хоста и ядра — одна таблица D3.
///
/// Чистые функции без IO: правила проверяются на любой ОС, потому что стиль
/// задаёт вариант, а не платформа процесса.
final class HostPaths {
  const HostPaths._({required bool windows}) : isWindows = windows;

  /// Хост POSIX: путь хоста и путь ядра совпадают.
  static const posix = HostPaths._(windows: false);

  /// Хост Windows: `C:\proj` ↔ `/c/proj`.
  static const windows = HostPaths._(windows: true);

  /// Вариант Windows; для тестов и ветвления хоста.
  final bool isWindows;

  // Контекст стиля хоста. Только явные контексты (D2).
  p.Context get _ctx => isWindows ? p.windows : p.posix;

  /// Строгий перевод пути хоста в путь ядра (таблица D3). Проверки идут
  /// сверху вниз, первая сработавшая решает; диска функция не касается.
  ///
  /// POSIX-вход не нормализуется (`Ok(h)` без изменений): `..` после symlink
  /// ядро ОС вычисляет не лексически, а ядро агента нормализует и проверяет
  /// `realpath` само (§4.4). На Windows нормализация лексическая и совпадает с
  /// Win32 (`GetFullPathName`).
  Result<String, HostPathError> toCore(String hostPath) {
    Err<String, HostPathError> fail(HostPathRejection r) =>
        Err(HostPathError(r, hostPath));

    if (hostPath.isEmpty) {
      return fail(HostPathRejection.empty);
    }
    if (hostPath.contains('\u0000')) {
      return fail(HostPathRejection.nul);
    }
    if (!isWindows) {
      return hostPath.startsWith('/')
          ? Ok(hostPath)
          : fail(HostPathRejection.notAbsolute);
    }

    // Префиксы проверяются до `p.windows`: он считает `\\?\…` UNC с сервером
    // `?`, а `//?/…` — путём от корня, Win32 же — пространством имён
    // устройств или UNC (D3).
    if (hostPath.length >= 2 &&
        _isSeparator(hostPath.codeUnitAt(0)) &&
        _isSeparator(hostPath.codeUnitAt(1))) {
      final third = hostPath.length > 2 ? hostPath[2] : null;
      final isNamespace = third == '?' || third == '.';
      final tail = hostPath.length > 3 ? hostPath.codeUnitAt(3) : null;
      if (isNamespace && (tail == null || _isSeparator(tail))) {
        return fail(HostPathRejection.device);
      }
      return fail(HostPathRejection.unc);
    }
    if (_isSeparator(hostPath.codeUnitAt(0))) {
      return fail(HostPathRejection.rootRelative);
    }
    if (_isDriveLetter(hostPath.codeUnitAt(0)) &&
        hostPath.length >= 2 &&
        hostPath[1] == ':') {
      if (hostPath.length == 2 || !_isSeparator(hostPath.codeUnitAt(2))) {
        return fail(HostPathRejection.driveRelative);
      }
    } else {
      return fail(HostPathRejection.notAbsolute);
    }

    final normalized = _ctx.normalize(hostPath);
    final parts = _ctx.split(normalized);
    final segments = parts.skip(1); // первый элемент — корень `C:\`
    if (segments.any(_isInvalidSegment)) {
      return fail(HostPathRejection.invalidSegment);
    }
    final drive = normalized[0].toLowerCase();
    return Ok('/$drive${segments.map((s) => '/$s').join()}');
  }

  /// Перевод результата ОС (`resolveSymbolicLinks`) в путь ядра (D3,
  /// «Результат realpath»). Для ввода клиента и конфигурации не используется:
  /// там `\\?\C:\x` остаётся `device` (Q1).
  ///
  /// Снимает префикс `\\?\` перед корнем диска, `\\?\UNC\…` — `unc`, прочие
  /// `\\?\…` (том без буквы) — `device`; остальное — как [toCore]. На POSIX
  /// совпадает с [toCore].
  Result<String, HostPathError> toCoreResolved(String osPath) {
    if (!isWindows || !osPath.startsWith(r'\\?\')) {
      return toCore(osPath);
    }
    final rest = osPath.substring(4);
    Err<String, HostPathError> fail(HostPathRejection r) =>
        Err(HostPathError(r, osPath));

    if (rest.length >= 2 &&
        _isDriveLetter(rest.codeUnitAt(0)) &&
        rest[1] == ':') {
      // `\\?\C:` без хвоста — корень тома с буквой.
      final drivePath = rest.length == 2 ? '$rest\\' : rest;
      return switch (toCore(drivePath)) {
        Ok(:final value) => Ok(value),
        Err(:final error) => fail(error.reason),
      };
    }
    final upper = rest.toUpperCase();
    if (upper == 'UNC' || upper.startsWith(r'UNC\')) {
      return fail(HostPathRejection.unc);
    }
    return fail(HostPathRejection.device);
  }

  /// Путь ядра → путь хоста; `null` — путь на этом хосте непредставим.
  ///
  /// Направление fail-closed (D3): путь ядра должен быть нормализован, первый
  /// сегмент — одна строчная ASCII-буква, остальные сегменты допустимы. Иначе
  /// Win32 прочитал бы сегмент иначе, чем ядро (`a\..\..\x`, `x.`, `f:s`,
  /// `nul.txt`). На POSIX — тождество.
  String? toHost(String corePath) {
    if (!isWindows) {
      return corePath;
    }
    if (!corePath.startsWith('/') || normalizePath('/', corePath) != corePath) {
      return null;
    }
    final segments = corePath.split('/').skip(1).toList();
    if (segments.isEmpty || segments.first.isEmpty) {
      return null; // корень `/`: у ядра нет диска
    }
    final drive = segments.first;
    if (drive.length != 1 ||
        drive.codeUnitAt(0) < 0x61 ||
        drive.codeUnitAt(0) > 0x7A) {
      return null;
    }
    final rest = segments.skip(1).toList();
    if (rest.any(_isInvalidSegment)) {
      return null;
    }
    return '${drive.toUpperCase()}:\\${rest.join(r'\')}';
  }
}

bool _isSeparator(int unit) => unit == 0x5C || unit == 0x2F; // `\` или `/`

bool _isDriveLetter(int unit) =>
    (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A);

const _forbiddenChars = r'\/:<>"|?*';

/// Имена устройств Win32 (D3). Список шире обычно цитируемого: лишний отказ
/// безопасен, пропущенное устройство — нет. Источник — документация Win32
/// «Naming Files, Paths, and Namespaces».
final _reserved = <String>{
  'CON',
  'PRN',
  'AUX',
  'NUL',
  for (var i = 0; i <= 9; i++) ...['COM$i', 'LPT$i'],
  'COM\u00B9',
  'COM\u00B2',
  'COM\u00B3',
  'LPT\u00B9',
  'LPT\u00B2',
  'LPT\u00B3',
  r'CONIN$',
  r'CONOUT$',
};

/// Сегмент недопустим, если Win32 понял бы его иначе, чем ядро (D3,
/// «Недопустимый сегмент»): запрещённые символы и коды 0–31, завершающая точка
/// или пробел, зарезервированное имя (само или с расширением).
bool _isInvalidSegment(String segment) {
  for (final unit in segment.codeUnits) {
    if (unit < 32 || _forbiddenChars.contains(String.fromCharCode(unit))) {
      return true;
    }
  }
  if (segment.endsWith('.') || segment.endsWith(' ')) {
    return true;
  }
  final dot = segment.indexOf('.');
  final stem = (dot < 0 ? segment : segment.substring(0, dot)).trimRight();
  return _reserved.contains(stem.toUpperCase());
}
