// Порядок и разбиение строк сайдбара по организации (задачи 2.1–2.4 change
// `add-session-management-actions`; spec agent-workbench-ui «Закрепление
// сессий», «Архивные сессии»; design.md D4): закреплённые над остальными,
// архивные уходят из основного списка в «Archived», архивная сессия с идущим
// ходом остаётся видимой по живому статусу.

import 'package:codelab_desktop/features/workbench/application/ui_mappers.dart';
import 'package:codelab_desktop/l10n/app_localizations_en.dart';
import 'package:codelab_ui/codelab_ui.dart';
import 'package:flutter_test/flutter_test.dart';

CodeLabSessionListItem _item(
  String id, {
  bool pinned = false,
  bool archived = false,
  CodeLabSessionStatus status = CodeLabSessionStatus.idle,
}) => CodeLabSessionListItem(
  id: id,
  title: id,
  status: status,
  pinned: pinned,
  archived: archived,
);

List<CodeLabSidebarProject> _groups(
  List<CodeLabSessionListItem> sessions, {
  Map<String, String> folders = const {},
}) => sidebarProjectsOf(
  selectedProjectPath: '/work/a',
  sessions: sessions,
  sessionFolders: folders,
  recentProjects: const [
    CodeLabRecentProject(path: '/work/a'),
    CodeLabRecentProject(path: '/work/b'),
  ],
  l10n: AppLocalizationsEn(),
);

List<String> _ids(List<CodeLabSessionListItem> items) => [
  for (final item in items) item.id,
];

void main() {
  test('pinned sessions go first, the rest keep their order', () {
    final groups = _groups([_item('a'), _item('b', pinned: true), _item('c')]);

    expect(_ids(groups.first.sessions), ['b', 'a', 'c']);
  });

  test('archived sessions leave the main list and fill the Archived view', () {
    final groups = _groups([
      _item('a'),
      _item('z', archived: true),
      _item('y', archived: true),
    ]);

    expect(_ids(groups.first.sessions), ['a']);
    expect(_ids(groups.first.archivedSessions), ['z', 'y']);
  });

  test('an archived session with a running turn stays in the main list by '
      'its live status', () {
    final groups = _groups([
      _item('z', archived: true, status: CodeLabSessionStatus.running),
      _item('w', archived: true, status: CodeLabSessionStatus.awaitingApproval),
    ]);

    expect(_ids(groups.first.sessions), ['z', 'w']);
    expect(_ids(groups.first.archivedSessions), ['z', 'w']);
  });

  test('a pinned archived session is archived, not pinned on top', () {
    final groups = _groups([_item('p', pinned: true, archived: true)]);

    expect(groups.first.sessions, isEmpty);
    expect(_ids(groups.first.archivedSessions), ['p']);
  });

  test('archived sessions of another project stay in that group', () {
    final groups = _groups(
      [_item('a'), _item('z', archived: true)],
      folders: const {'z': '/work/b'},
    );

    final other = groups.singleWhere((g) => g.path == '/work/b');
    expect(other.sessions, isEmpty);
    expect(_ids(other.archivedSessions), ['z']);
    expect(other.expanded, isFalse);
  });
}
