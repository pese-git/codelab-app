import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

/// Правило доверия к папке проекта: одно для `config check` и моста
/// `codelab_setup` (design.md change `add-settings-agents-modes`, D7; SETUP-8;
/// CFG-3, D4 change `add-agent-project-files`). Fail-closed: путь, который не
/// разрешился, недоверенный.
void main() {
  late String base;
  late String repo;

  setUp(() {
    final tmp = Directory.systemTemp.createTempSync('project_trust_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    base = tmp.resolveSymbolicLinksSync();
    repo = '$base/repo';
    Directory(repo).createSync(recursive: true);
  });

  CoreConfig config(List<String> trusted) => CoreConfig(
    defaultModel: ModelRef(
      provider: 'test',
      id: 'model-1',
      api: ProviderApi.openaiChat,
      baseUrl: Uri.parse('http://localhost:8080/v1'),
      contextWindow: 32000,
      maxOutputTokens: 4096,
    ),
    trustedProjects: trusted,
  );

  test('папка из trusted_projects доверенная, cwd канонический', () async {
    final trust = await projectTrustAt(
      config: config([repo]),
      folder: repo,
      environment: const {},
    );

    expect(trust.cwd, repo);
    expect(trust.trusted, isTrue);
  });

  test('папка вне trusted_projects недоверенная', () async {
    final trust = await projectTrustAt(
      config: config(const []),
      folder: repo,
      environment: const {},
    );

    expect(trust.trusted, isFalse);
  });

  test(
    'symlink на доверенную папку даёт канонический путь и доверие',
    () async {
      Link('$base/link').createSync(repo);

      final trust = await projectTrustAt(
        config: config([repo]),
        folder: '$base/link',
        environment: const {},
      );

      expect(trust.cwd, repo);
      expect(trust.trusted, isTrue);
    },
  );

  test('несуществующая папка недоверенная (fail-closed)', () async {
    final trust = await projectTrustAt(
      config: config([repo]),
      folder: '$base/missing',
      environment: const {},
    );

    expect(trust.trusted, isFalse);
  });

  // client-agent-setup «Одно правило доверия с config check»: функция
  // `config check` (`loadProjectExtensions`) и `projectTrustAt` дают одно
  // доверие для папки, открытой по пути-ссылке.
  test('loadProjectExtensions и projectTrustAt согласны для ссылки', () async {
    Link('$base/link').createSync(repo);
    final cfg = config([repo]);

    final trust = await projectTrustAt(
      config: cfg,
      folder: '$base/link',
      environment: const {},
    );
    final extensions = await loadProjectExtensions(
      cwd: '$base/link',
      config: cfg,
      environment: {'CODELAB_HOME': '$base/home'},
    );

    expect(extensions.cwd, trust.cwd);
    expect(extensions.trusted, trust.trusted);
    expect(extensions.trusted, isTrue);
  });

  // Папка пользователя вне модели путей (spec agent-configuration «Папка
  // проекта пользователя вне модели путей»; design.md change
  // `unify-host-paths`, D6 «Папка пользователя в адаптерах»; задача 3.6е).
  // Идёт на любой ОС: стиль задаёт `HostPaths`, а не платформа процесса.
  group('a folder outside the path model (D6)', () {
    test(r'UNC folder: no exception, untrusted, no cwd, the reason as '
        'problem', () async {
      final trust = await projectTrustAt(
        config: config([r'\\server\share\proj']),
        folder: r'\\server\share\proj',
        environment: const {},
        hostPaths: HostPaths.windows,
      );

      expect(trust.trusted, isFalse);
      expect(trust.cwd, isNull);
      expect(
        trust.problem,
        'the working directory is not supported: UNC and device paths',
      );
    });

    test(r'C:\work\proj: realpath is asked with the core path and the '
        'canonical cwd is a core path (scenario "Канонизация папки по пути '
        'ядра")', () async {
      final asked = <String>[];

      final trust = await IOOverrides.runZoned(
        () => projectTrustAt(
          config: config(const []),
          folder: r'C:\work\proj',
          environment: const {},
          hostPaths: HostPaths.windows,
        ),
        createFile: (path) {
          asked.add(path);
          return _ResolvingFile(path, r'C:\work\proj');
        },
      );

      // Метод окружения принял путь ядра `/c/work/proj`, а к диску пошёл его
      // перевод в форму хоста.
      expect(asked, [r'C:\work\proj']);
      expect(trust.cwd, '/c/work/proj');
      expect(trust.problem, isNull);
    });
  });
}

/// Файл-подмена: `resolveSymbolicLinks` отдаёт заданный путь без диска.
final class _ResolvingFile implements File {
  _ResolvingFile(this.path, this._resolved);

  @override
  final String path;

  final String _resolved;

  @override
  Future<String> resolveSymbolicLinks() async => _resolved;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
