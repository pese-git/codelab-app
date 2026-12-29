// `ScenarioAgent.skipReason` для фикстур с `setup.mcp` (change
// `add-agent-mcp-client`, D15; spec cli-scenario-driver «Команда
// test-scenario»).
import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_cli/codelab_cli.dart';
import 'package:codelab_acp_transports/io.dart' show WebSocketAcpTransport;
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

AcpFixture _fixture(String id) =>
    loadFixtureCorpus().firstWhere((f) => f.id == id);

ScenarioAgent _agent(String command, [List<String> args = const []]) =>
    ScenarioAgent(
      StdioProfile(id: 'a', label: 'a', command: command, args: args),
      environment: const {},
    );

void main() {
  secretTokenTests();
  backgroundTerminalTests();
  backgroundStreamTests();
  final withMcp = _fixture('acp/mcp-stdio-tool-call');

  test('fixture setup.mcp is non-empty (guard for the tests below)', () {
    expect(withMcp.setup.mcp, isNotEmpty);
  });

  test('codelab-agent skips a fixture with setup.mcp', () {
    expect(
      _agent('codelab-agent', ['serve', '--stdio']).skipReason(withMcp),
      contains('setup.mcp cannot be passed to the agent process'),
    );
  });

  test('a third-party agent skips a fixture with setup.mcp', () {
    expect(
      _agent('some-agent').skipReason(withMcp),
      contains('setup.mcp cannot be passed to the agent process'),
    );
  });

  test('a replay agent taking {fixture} plays a fixture with setup.mcp', () {
    expect(_agent('replay', ['{fixture}']).skipReason(withMcp), isNull);
  });

  test('codelab-agent does not skip a fixture without setup.mcp', () {
    final plain = _fixture('acp/prompt-text-end-turn');
    expect(plain.setup.mcp, isEmpty);
    expect(_agent('codelab-agent').skipReason(plain), isNull);
  });

  group('embedded agent', () {
    const embedded = EmbeddedProfile(
      id: 'embedded',
      label: 'Embedded agent',
      hostProfile: 'embedded-cli',
    );
    final agent = ScenarioAgent(embedded, environment: const {});

    test('plays a plain fixture with an llm block', () {
      expect(agent.skipReason(_fixture('acp/prompt-text-end-turn')), isNull);
    });

    test('skips setup.mcp', () {
      expect(
        agent.skipReason(withMcp),
        contains('setup.mcp cannot be passed to the agent process'),
      );
    });

    test('skips setup.sessions, setup.config, setup.web and a foreign host '
        'profile with the reason', () {
      final corpus = loadFixtureCorpus();
      var checked = 0;
      for (final (label, test) in <(String, bool Function(AcpFixture))>[
        ('setup.sessions', (f) => f.setup.sessions.isNotEmpty),
        ('setup.config', (f) => f.setup.config != null),
        ('setup.web', (f) => f.setup.web != null),
        (
          'setup.profile',
          (f) =>
              f.setup.profile != null &&
              !const {'agent-serve', 'embedded-cli'}.contains(f.setup.profile),
        ),
      ]) {
        final fixture = corpus
            .where((f) => test(f) && f.setup.mcp.isEmpty)
            .firstOrNull;
        // Не каждый вид входа есть в корпусе сегодня (`setup.web` — нет):
        // проверяется то, что есть, но не меньше двух видов.
        if (fixture == null) {
          continue;
        }
        checked++;

        expect(
          agent.skipReason(fixture),
          allOf(isNotNull, contains('embedded'), contains(label)),
          reason: fixture.id,
        );
      }
      expect(checked, greaterThanOrEqualTo(2));
    });

    test('is not the codelab-agent binary and takes no {fixture}', () {
      expect(agent.isCodelabAgent, isFalse);
      expect(agent.takesFixture, isFalse);
    });
  });
}

/// Хранилище секретов в памяти для проверки токена `secret:`.
final class _MemorySecrets implements ProfileSecrets {
  _MemorySecrets(this.values);

  final Map<String, String> values;

  @override
  ProfileSecretBackend get backend =>
      const ProfileSecretBackend(id: 'file', writable: true);

  @override
  Future<List<String>> names() async => values.keys.toList();

  @override
  Future<bool> isSet(String name) async => values.containsKey(name);

  @override
  Future<String?> read(String name) async => values[name];

  @override
  Future<ProfileSecretWrite> store(String name, SecretText value) async =>
      const Stored();

  @override
  Future<ProfileSecretDelete> delete(String name) async => const Deleted();
}

void secretTokenTests() {
  test('a secret: WebSocket profile of test-scenario takes the token from '
      'the stored secrets (ревью итерации 1, add-provider-setup-ui)', () async {
    final agent = ScenarioAgent(
      WebSocketProfile(
        id: 'devbox',
        label: 'Devbox',
        uri: Uri.parse('ws://127.0.0.1:1/acp'),
        tokenRef: 'secret:codelab/profiles/devbox/token',
      ),
      environment: const {},
      profileSecrets: _MemorySecrets({
        'codelab/profiles/devbox/token': 'fake-token-value',
      }),
    );

    final connection = await agent.connector(fixturePath: 'x.json')(
      AgentFixtureSetup(
        fixture: _fixture('acp/prompt-text-end-turn'),
        cwd: Directory.systemTemp.path,
      ),
    );

    expect(
      (connection.client as WebSocketAcpTransport).config.token,
      'fake-token-value',
    );
    await connection.agent.stop();
  });
}

const _backgroundReason =
    'background commands through the client terminal depend on the harness '
    'clock and job ids';

/// Копия фоновой фикстуры с изменённым `setup.profile` и/или флагом
/// `run_in_background` вызова `exec` (`null` профиль — ключ убирается, то есть
/// профиль по умолчанию `agent-serve`).
AcpFixture _variant({required String? profile, required bool background}) {
  final source = _fixture('acp/tool-exec-background-terminal');
  final json =
      jsonDecode(File(source.sourcePath!).readAsStringSync())
          as Map<String, Object?>;
  final setup = json['setup']! as Map<String, Object?>;
  if (profile == null) {
    setup.remove('profile');
  } else {
    setup['profile'] = profile;
  }
  final steps = (json['llm']! as Map<String, Object?>)['steps']! as List;
  final exec =
      ((steps.first as Map)['reply'] as List).first['toolCall']['arguments']
          as Map;
  exec['run_in_background'] = background;
  return AcpFixture.fromJson(
    json,
    fileName: 'tool-exec-background-terminal.json',
  );
}

/// Правило пропуска фона через терминал клиента (change `add-background-jobs`,
/// D15.6; spec cli-scenario-driver «Фоновая фикстура через терминал клиента»).
void backgroundTerminalTests() {
  group('background exec through the client terminal (D15.6)', () {
    const embedded = EmbeddedProfile(
      id: 'embedded',
      label: 'Embedded agent',
      hostProfile: 'embedded-cli',
    );
    final agents = <String, ScenarioAgent>{
      'embedded': ScenarioAgent(embedded, environment: const {}),
      'codelab-agent': _agent('codelab-agent', ['serve', '--stdio']),
    };

    for (final MapEntry(key: name, value: agent) in agents.entries) {
      group(name, () {
        test('skips the corpus fixture (explicit agent-serve)', () {
          final fixture = _fixture('acp/tool-exec-background-terminal');
          expect(fixture.setup.profile, 'agent-serve');
          expect(agent.skipReason(fixture), _backgroundReason);
        });

        test('skips when the host profile is the default', () {
          final fixture = _variant(profile: null, background: true);
          expect(fixture.setup.profile, isNull);
          expect(agent.skipReason(fixture), _backgroundReason);
        });

        test('plays a fixture with run_in_background: false', () {
          final fixture = _variant(profile: 'agent-serve', background: false);
          expect(agent.skipReason(fixture), isNull);
        });

        test('does not skip a fixture with another host profile by this '
            'rule', () {
          final fixture = _variant(profile: 'embedded-cli', background: true);
          expect(agent.skipReason(fixture), isNot(_backgroundReason));
        });
      });
    }

    test('embedded plays acp/tool-exec-background-local (embedded-cli)', () {
      expect(
        agents['embedded']!.skipReason(
          _fixture('acp/tool-exec-background-local'),
        ),
        isNull,
      );
    });

    test('a replay agent taking {fixture} plays the fixture', () {
      expect(
        _agent('replay', [
          '{fixture}',
        ]).skipReason(_fixture('acp/tool-exec-background-terminal')),
        isNull,
      );
    });

    test('a fixture without background exec is not skipped by this rule', () {
      final plain = _fixture('acp/prompt-text-end-turn');
      for (final agent in agents.values) {
        expect(agent.skipReason(plain), isNull);
      }
    });
  });
}

const _streamReason =
    'background output stream depends on the harness clock and job ids';

/// Сценарий `cli-scenario-driver` «Фоновая фикстура с потоком background»
/// (change `stream-background-job-output`, D8, задача 1.16).
void backgroundStreamTests() {
  group('background output stream (D8)', () {
    const embedded = EmbeddedProfile(
      id: 'embedded',
      label: 'Embedded agent',
      hostProfile: 'embedded-cli',
    );
    final agents = <String, ScenarioAgent>{
      'embedded': ScenarioAgent(embedded, environment: const {}),
      'codelab-agent': _agent('codelab-agent', ['serve', '--stdio']),
    };

    for (final MapEntry(key: name, value: agent) in agents.entries) {
      test('$name skips acp/tool-exec-background-local-stream', () {
        final fixture = _fixture('acp/tool-exec-background-local-stream');
        expect(fixture.setup.profile, 'embedded-cli');
        expect(agent.skipReason(fixture), _streamReason);
      });
    }

    test('embedded plays acp/tool-exec-background-local (no background '
        'declared by the client)', () {
      expect(
        agents['embedded']!.skipReason(
          _fixture('acp/tool-exec-background-local'),
        ),
        isNull,
      );
    });

    test('a replay agent taking {fixture} plays the stream fixture', () {
      expect(
        _agent('replay', [
          '{fixture}',
        ]).skipReason(_fixture('acp/tool-exec-background-local-stream')),
        isNull,
      );
    });
  });
}
