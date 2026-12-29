// Таблица кейсов `HostPaths` (spec agent-execution-env «Перевод путей хоста и
// ядра», «Путь хоста Windows в путь ядра», «Путь хоста POSIX в путь ядра»,
// «Путь ядра в путь хоста»; design.md change `unify-host-paths`, D3, D9).
//
// Почему: правило перевода одно, и его границы (UNC, префиксы устройств,
// сегменты, которые Win32 читает иначе) защищают containment, поэтому они
// записаны одной таблицей `(стиль, метод, вход, ожидание)`, а не россыпью
// тестов. Таблица — чистые данные: на Linux и на Windows результат один (D9).
//
// Для чего: `host_paths_test.dart` гоняет строки и проверяет свойство круга;
// другие тесты (сервер, адаптеры) могут брать отсюда входы.
//
// Как читать запись: в Dart `r'…'` — буквальный `\`, как в code span сценариев
// spec (`\\?\C:\x` — два `\`, `?`, `\`); U+0000 записан как `'\u0000'`
// (в сценариях — `<NUL>`).
import 'package:codelab_agent_core/codelab_agent_core.dart';

/// Какой метод `HostPaths` проверяет строка.
enum HostMethod { toCore, toCoreResolved, toHost }

/// Строка таблицы.
///
/// Для `toCore`/`toCoreResolved`: [ok] — ожидаемый путь ядра, иначе
/// [rejection] — причина `Err`. Для `toHost`: [ok] — путь хоста, `null` (оба
/// поля пусты) — путь непредставим на хосте.
final class HostPathCase {
  const HostPathCase.ok(this.windows, this.method, this.input, String this.ok)
    : rejection = null;

  const HostPathCase.err(
    this.windows,
    this.method,
    this.input,
    HostPathRejection this.rejection,
  ) : ok = null;

  /// `toHost` → `null`.
  const HostPathCase.unrepresentable(this.windows, this.input)
    : method = HostMethod.toHost,
      ok = null,
      rejection = null;

  /// `true` — `HostPaths.windows`, `false` — `HostPaths.posix`.
  final bool windows;
  final HostMethod method;
  final String input;
  final String? ok;
  final HostPathRejection? rejection;

  HostPaths get paths => windows ? HostPaths.windows : HostPaths.posix;

  /// Читаемое имя теста: U+0000 заменён на `<NUL>`.
  String get title {
    final style = windows ? 'windows' : 'posix';
    final shown = input.replaceAll('\u0000', '<NUL>');
    final expected = rejection != null
        ? 'Err(${rejection!.name})'
        : ok != null
        ? 'Ok($ok)'
        : 'null';
    return '$style.${method.name}("$shown") -> $expected';
  }
}

/// Зарезервированные имена устройств Win32 (design.md, D3).
///
/// Список шире обычно цитируемого (`COM0`, `LPT0`, надстрочные цифры,
/// `CONIN$`/`CONOUT$`): лишний отказ безопасен, пропущенное устройство — нет.
/// Источник — документация Win32 «Naming Files, Paths, and Namespaces».
const reservedNames = <String>[
  'CON',
  'PRN',
  'AUX',
  'NUL',
  'COM0',
  'COM1',
  'COM2',
  'COM3',
  'COM4',
  'COM5',
  'COM6',
  'COM7',
  'COM8',
  'COM9',
  'LPT0',
  'LPT1',
  'LPT2',
  'LPT3',
  'LPT4',
  'LPT5',
  'LPT6',
  'LPT7',
  'LPT8',
  'LPT9',
  'COM\u00B9',
  'COM\u00B2',
  'COM\u00B3',
  'LPT\u00B9',
  'LPT\u00B2',
  'LPT\u00B3',
  'CONIN\$',
  'CONOUT\$',
];

/// Варианты сегмента для зарезервированного имени [name]: оба регистра, с
/// расширением и с пробелом перед расширением (design.md, D3).
List<String> reservedSegments(String name) {
  final lower = name.toLowerCase();
  return [
    for (final n in {name, lower}) ...[n, '$n.txt', '$n .md', '$n.tar.gz'],
  ];
}

const _w = true;
const _p = false;
const _core = HostMethod.toCore;
const _resolved = HostMethod.toCoreResolved;

/// Вся таблица. Порядок строк — порядок сценариев spec.
final List<HostPathCase> hostPathCases = [
  // --- «Путь с корнем диска» ---
  const HostPathCase.ok(_w, _core, r'C:\proj', '/c/proj'),
  const HostPathCase.ok(_w, _core, 'c:/proj', '/c/proj'),
  const HostPathCase.ok(_w, _core, r'C:\proj\', '/c/proj'),
  const HostPathCase.ok(_w, _core, r'C:/a\b', '/c/a/b'),
  const HostPathCase.ok(_w, _core, r'C:\', '/c'),
  const HostPathCase.ok(_w, _core, 'C:/', '/c'),
  const HostPathCase.ok(_w, _core, r'C:\Proj\Src', '/c/Proj/Src'),
  const HostPathCase.ok(_w, _core, r'C:\a\.\b\..\c', '/c/a/c'),
  const HostPathCase.ok(_w, _core, r'C:\..\x', '/c/x'),
  // Завершающая точка сегмента `a.` снимается нормализацией `..`: сегменты
  // проверяются после неё.
  const HostPathCase.ok(_w, _core, r'C:\a.\..\b', '/c/b'),
  // Регистр сегментов сохраняется (D4), похожие на зарезервированные имена
  // допустимы.
  const HostPathCase.ok(_w, _core, r'C:\proj\.codelab', '/c/proj/.codelab'),
  const HostPathCase.ok(_w, _core, r'C:\proj\console', '/c/proj/console'),
  const HostPathCase.ok(_w, _core, r'C:\proj\com10', '/c/proj/com10'),
  const HostPathCase.ok(_w, _core, r'C:\proj\nul_x', '/c/proj/nul_x'),
  const HostPathCase.ok(_w, _core, r'C:\proj\a.b', '/c/proj/a.b'),

  // --- «Отказы с причиной в порядке проверок» ---
  const HostPathCase.err(_w, _core, '', HostPathRejection.empty),
  const HostPathCase.err(_w, _core, 'C:\\a\u0000b', HostPathRejection.nul),
  const HostPathCase.err(_w, _core, r'\\?\C:\x', HostPathRejection.device),
  const HostPathCase.err(_w, _core, r'\\.\pipe\x', HostPathRejection.device),
  const HostPathCase.err(_w, _core, r'\\.\C:\x', HostPathRejection.device),
  const HostPathCase.err(_w, _core, r'\/?/C:/x', HostPathRejection.device),
  const HostPathCase.err(_w, _core, '//?/C:/x', HostPathRejection.device),
  const HostPathCase.err(_w, _core, r'\\?', HostPathRejection.device),
  const HostPathCase.err(_w, _core, r'\\.', HostPathRejection.device),
  const HostPathCase.err(_w, _core, r'\\server\share\x', HostPathRejection.unc),
  const HostPathCase.err(_w, _core, '//server/share/x', HostPathRejection.unc),
  const HostPathCase.err(_w, _core, r'\foo', HostPathRejection.rootRelative),
  const HostPathCase.err(_w, _core, '/foo', HostPathRejection.rootRelative),
  const HostPathCase.err(_w, _core, '/c/proj', HostPathRejection.rootRelative),
  const HostPathCase.err(
    _w,
    _core,
    r'\??\C:\x',
    HostPathRejection.rootRelative,
  ),
  const HostPathCase.err(_w, _core, 'C:demo', HostPathRejection.driveRelative),
  const HostPathCase.err(_w, _core, 'C:', HostPathRejection.driveRelative),
  const HostPathCase.err(_w, _core, 'demo', HostPathRejection.notAbsolute),
  const HostPathCase.err(_w, _core, r'.\demo', HostPathRejection.notAbsolute),
  const HostPathCase.err(_w, _core, r'..\x', HostPathRejection.notAbsolute),
  // Буква диска — только ASCII: `Ä:` — сегмент относительного пути.
  const HostPathCase.err(_w, _core, r'Ä:\x', HostPathRejection.notAbsolute),

  // --- «Недопустимый сегмент пути хоста» ---
  const HostPathCase.err(
    _w,
    _core,
    r'C:\proj\x.',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    'C:\\proj\\x ',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    r'C:\a:b',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    r'C:\proj\CON',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    r'C:\proj\nul.txt',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    r'C:\proj\Aux .md',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    r'C:\proj\a*b',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    r'C:\proj\a<b',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    r'C:\proj\a>b',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    'C:\\proj\\a"b',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    r'C:\proj\a|b',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    r'C:\proj\a?b',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    'C:\\proj\\a\u0001b',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(
    _w,
    _core,
    'C:\\proj\\a\u001fb',
    HostPathRejection.invalidSegment,
  ),
  // Сегмент проверяется после нормализации, поэтому `..` не прячет его.
  const HostPathCase.err(
    _w,
    _core,
    r'C:\proj\x.\y',
    HostPathRejection.invalidSegment,
  ),
  for (final name in reservedNames)
    for (final segment in reservedSegments(name))
      HostPathCase.err(
        _w,
        _core,
        'C:\\proj\\$segment',
        HostPathRejection.invalidSegment,
      ),

  // --- «Результат realpath ОС» (`toCoreResolved`) ---
  const HostPathCase.ok(_w, _resolved, r'C:\x', '/c/x'),
  const HostPathCase.ok(_w, _resolved, r'\\?\C:\x', '/c/x'),
  const HostPathCase.ok(_w, _resolved, r'\\?\c:\Proj\Src', '/c/Proj/Src'),
  const HostPathCase.err(
    _w,
    _resolved,
    r'\\?\UNC\s\sh\x',
    HostPathRejection.unc,
  ),
  const HostPathCase.err(_w, _resolved, r'\\s\sh\x', HostPathRejection.unc),
  const HostPathCase.err(
    _w,
    _resolved,
    r'\\?\Volume{0b1c2d3e-0000-0000-0000-000000000000}\x',
    HostPathRejection.device,
  ),
  const HostPathCase.err(_w, _resolved, r'\\.\C:\x', HostPathRejection.device),
  // После снятия префикса действует то же правило сегментов.
  const HostPathCase.err(
    _w,
    _resolved,
    r'\\?\C:\x.',
    HostPathRejection.invalidSegment,
  ),
  const HostPathCase.err(_w, _resolved, '', HostPathRejection.empty),
  // Ввод клиента и конфигурации идёт только через `toCore`: там `\\?\C:\x`
  // по-прежнему устройство (Q1).
  const HostPathCase.err(_w, _core, r'\\?\C:\x', HostPathRejection.device),
  // POSIX: `toCoreResolved` совпадает с `toCore`.
  const HostPathCase.ok(_p, _resolved, '/work/demo/x', '/work/demo/x'),
  const HostPathCase.err(
    _p,
    _resolved,
    r'C:\proj',
    HostPathRejection.notAbsolute,
  ),

  // --- «Путь Windows на POSIX-хосте» ---
  const HostPathCase.err(_p, _core, r'C:\proj', HostPathRejection.notAbsolute),
  const HostPathCase.ok(_p, _core, '/work/demo/../x', '/work/demo/../x'),
  const HostPathCase.ok(_p, _core, '/work/demo', '/work/demo'),
  const HostPathCase.ok(_p, _core, '/', '/'),
  const HostPathCase.err(_p, _core, 'work/demo', HostPathRejection.notAbsolute),
  const HostPathCase.err(_p, _core, '', HostPathRejection.empty),
  const HostPathCase.err(_p, _core, '/a\u0000b', HostPathRejection.nul),

  // --- «Обратный перевод Windows и круг» ---
  const HostPathCase.ok(
    _w,
    HostMethod.toHost,
    '/c/proj/a.txt',
    r'C:\proj\a.txt',
  ),
  const HostPathCase.ok(_w, HostMethod.toHost, '/c', r'C:\'),
  const HostPathCase.ok(_w, HostMethod.toHost, '/c/Proj/Src', r'C:\Proj\Src'),
  const HostPathCase.unrepresentable(_w, '/'),
  const HostPathCase.unrepresentable(_w, '/foo'),
  const HostPathCase.unrepresentable(_w, '/server/share'),
  const HostPathCase.unrepresentable(_w, '/C/proj'),
  const HostPathCase.unrepresentable(_w, 'c/proj'),
  const HostPathCase.unrepresentable(_w, '/c/proj/'),

  // --- «Сегмент, который Win32 читает иначе» ---
  const HostPathCase.unrepresentable(_w, r'/c/proj/a\..\..\x'),
  const HostPathCase.unrepresentable(_w, '/c/proj/x.'),
  const HostPathCase.unrepresentable(_w, '/c/proj/x '),
  const HostPathCase.unrepresentable(_w, '/c/proj/f:s'),
  const HostPathCase.unrepresentable(_w, '/c/proj/CON'),
  const HostPathCase.unrepresentable(_w, '/c/proj/nul.txt'),
  const HostPathCase.unrepresentable(_w, '/c/proj/a\u0000b'),
  const HostPathCase.unrepresentable(_w, '/c/proj//x'),
  const HostPathCase.unrepresentable(_w, '/c/proj/../x'),
  const HostPathCase.unrepresentable(_w, '/c/proj/./x'),
  for (final name in reservedNames)
    for (final segment in reservedSegments(name))
      HostPathCase.unrepresentable(_w, '/c/proj/$segment'),

  // --- «Обратный перевод POSIX» ---
  const HostPathCase.ok(
    _p,
    HostMethod.toHost,
    '/work/demo/a.txt',
    '/work/demo/a.txt',
  ),
  const HostPathCase.ok(_p, HostMethod.toHost, '/', '/'),
];
