// Разбор флагов `codelab` (tasks 1.4; spec codelab-cli «Команда codelab и
// разбор флагов»; design.md change `add-codelab-cli`, D1, D2).

import 'package:codelab_cli/codelab_cli.dart';
import 'package:test/test.dart';

void main() {
  test('without -p or a subcommand the mode is the REPL', () {
    final options = parseCliArgs([]);

    expect(options.command, CliCommand.repl);
    expect(options.prompt, isNull);
    expect(options.approve, ApprovePolicy.reject);
  });

  test('positional arguments are the first REPL message', () {
    final options = parseCliArgs(['fix', 'the', 'bug']);

    expect(options.command, CliCommand.repl);
    expect(options.positional, ['fix', 'the', 'bug']);
  });

  test('-p selects the headless mode with the text as is', () {
    final options = parseCliArgs(['-p', 'hello world', '-a', 'py']);

    expect(options.command, CliCommand.headless);
    expect(options.prompt, 'hello world');
    expect(options.agent, 'py');
  });

  test('--debug-secrets is a flag without a value, off by default '
      '(spec «Встроенный агент в CLI», D5)', () {
    expect(parseCliArgs(['-p', 'hi']).debugSecrets, isFalse);
    expect(
      parseCliArgs([
        '--debug-secrets',
        '-a',
        'embedded',
        '-p',
        'hi',
      ]).debugSecrets,
      isTrue,
    );
  });

  test('--debug-llm-errors is a flag without a value, off by default; the '
      'help warns that the body may echo the request '
      '(design.md change log-provider-error-body, D11)', () {
    expect(parseCliArgs(['-p', 'hi']).debugLlmErrors, isFalse);
    expect(
      parseCliArgs([
        '--debug-llm-errors',
        '-a',
        'embedded',
        '-p',
        'hi',
      ]).debugLlmErrors,
      isTrue,
    );
    expect(cliUsage(), contains('--debug-llm-errors'));
    expect(cliUsage(), contains('request'));
  });

  test('-f selects the headless mode with a prompt file', () {
    expect(parseCliArgs(['-f', 'task.md']).promptFile, 'task.md');
    expect(parseCliArgs(['-f', '-']).command, CliCommand.headless);
  });

  test('connection and session flags', () {
    final options = parseCliArgs([
      '--agent',
      'stdio:codelab-agent serve --stdio',
      '-C',
      '/work',
      '-m',
      'gpt',
      '--mode',
      'ask',
      '-r',
      'session-1',
      '--no-color',
      '-v',
    ]);

    expect(options.agent, 'stdio:codelab-agent serve --stdio');
    expect(options.cwd, '/work');
    expect(options.model, 'gpt');
    expect(options.configMode, 'ask');
    expect(options.resume, 'session-1');
    expect(options.noColor, isTrue);
    expect(options.verbose, isTrue);
  });

  test('--approve accepts the three policies', () {
    expect(
      parseCliArgs(['-p', 'x', '--approve', 'read-only']).approve,
      ApprovePolicy.readOnly,
    );
    expect(
      parseCliArgs(['-p', 'x', '--approve', 'allow-all']).approve,
      ApprovePolicy.allowAll,
    );
    expect(
      () => parseCliArgs(['-p', 'x', '--approve', 'maybe']),
      throwsA(isA<UsageError>()),
    );
  });

  test('--timeout parses durations', () {
    expect(
      parseCliArgs(['-p', 'x', '--timeout', '90s']).timeout,
      const Duration(seconds: 90),
    );
    expect(
      parseCliArgs(['-p', 'x', '--timeout', '10m']).timeout,
      const Duration(minutes: 10),
    );
    expect(
      parseCliArgs(['-p', 'x', '--timeout', '1h30m']).timeout,
      const Duration(hours: 1, minutes: 30),
    );
    for (final bad in ['soon', '10', '0s', '-5s']) {
      expect(
        () => parseCliArgs(['-p', 'x', '--timeout', bad]),
        throwsA(isA<UsageError>()),
        reason: bad,
      );
    }
  });

  test('--resume together with --continue is a usage error', () {
    expect(
      () => parseCliArgs(['-r', 'a', '-c']),
      throwsA(
        isA<UsageError>().having(
          (e) => e.message,
          'message',
          contains('--continue'),
        ),
      ),
    );
  });

  test('-p together with -f is a usage error', () {
    expect(
      () => parseCliArgs(['-p', 'x', '-f', 'y']),
      throwsA(isA<UsageError>()),
    );
  });

  test('positional arguments together with -p are a usage error', () {
    expect(
      () => parseCliArgs(['-p', 'x', 'extra']),
      throwsA(isA<UsageError>()),
    );
  });

  test('flags of later changes are not registered', () {
    for (final flag in [
      ['--output-format', 'stream-json'],
      ['--include-thoughts'],
      ['--include-acp'],
      ['--input-format', 'text'],
      ['--trace-file', 'x'],
      ['--session', 'x'],
      ['--permission-mode', 'ask'],
      ['--config', 'x.yaml'],
    ]) {
      expect(
        () => parseCliArgs(['-p', 'hi', ...flag]),
        throwsA(
          isA<UsageError>().having(
            (e) => e.message,
            'message',
            startsWith('Unknown flag ${flag.first}'),
          ),
        ),
        reason: flag.first,
      );
    }
  });

  // `provider` и `mcp` убраны из списка: теперь это зарегистрированные
  // подкоманды (change `add-config-writer-and-reload`, D6).
  test('subcommands of later stages are unknown commands', () {
    for (final command in [
      'sessions',
      'update',
      'login',
      'logout',
      'trajectory',
    ]) {
      expect(
        () => parseCliArgs([command, 'x']),
        throwsA(
          isA<UsageError>().having(
            (e) => e.message,
            'message',
            'Unknown command $command',
          ),
        ),
        reason: command,
      );
    }
  });

  test('profiles is a subcommand with its own arguments', () {
    final options = parseCliArgs(['profiles', 'add', 'py', 'stdio:python']);

    expect(options.command, CliCommand.profiles);
    expect(options.positional, ['add', 'py', 'stdio:python']);
  });

  test('--version and --help', () {
    expect(parseCliArgs(['--version']).command, CliCommand.version);
    expect(parseCliArgs(['--help']).command, CliCommand.help);
    expect(parseCliArgs(['-h']).command, CliCommand.help);
  });

  // Алиас `codelab serve` (change `retire-python-agent`, задача 1.1; D8;
  // spec codelab-cli «Алиас codelab serve»).
  group('serve alias', () {
    test('serve as the first word hands every other word to the agent', () {
      final options = parseCliArgs(['serve', '--stdio', '--port', '1']);

      expect(options.command, CliCommand.serveAlias);
      expect(options.positional, ['--stdio', '--port', '1']);
    });

    test('serve without flags is the alias too (Q2)', () {
      final options = parseCliArgs(['serve']);

      expect(options.command, CliCommand.serveAlias);
      expect(options.positional, isEmpty);
    });

    test('--help after serve belongs to codelab-agent, not to codelab', () {
      final options = parseCliArgs(['serve', '--help']);

      expect(options.command, CliCommand.serveAlias);
      expect(options.positional, ['--help']);
    });

    test('codelab flags after serve are not parsed by codelab', () {
      final options = parseCliArgs(['serve', '-p', 'x', '--agent', 'y']);

      expect(options.command, CliCommand.serveAlias);
      expect(options.positional, ['-p', 'x', '--agent', 'y']);
    });

    test('serve not in the first place is the first REPL message', () {
      for (final args in [
        ['--', 'serve'],
        ['-v', 'serve'],
      ]) {
        final options = parseCliArgs(args);

        expect(options.command, CliCommand.repl, reason: '$args');
        expect(options.positional, ['serve'], reason: '$args');
      }
    });

    test('the usage text does not mention the alias (task 1.8)', () {
      expect(cliUsage(), isNot(contains('codelab serve')));
    });
  });

  test('the usage text lists the MVP flags and no later ones', () {
    final text = cliUsage();

    expect(text, contains('--agent'));
    expect(text, contains('--print'));
    expect(text, contains('--approve'));
    expect(text, isNot(contains('--output-format')));
  });

  test('test-scenario takes paths, --agent, --filter and --timeout', () {
    final options = parseCliArgs([
      'test-scenario',
      'fixtures/acp',
      'one.json',
      '--agent',
      'stdio:agent',
      '--filter',
      'acp/session-*',
      '--timeout',
      '10s',
    ]);

    expect(options.command, CliCommand.testScenario);
    expect(options.positional, ['fixtures/acp', 'one.json']);
    expect(options.agent, 'stdio:agent');
    expect(options.filter, 'acp/session-*');
    expect(options.timeout, const Duration(seconds: 10));
  });

  // Task 1.10 change `switch-default-agent-to-dart`; D8.
  test('test-scenario --junit takes a file and is listed in the help', () {
    final options = parseCliArgs([
      'test-scenario',
      'x',
      '-a',
      'stdio:agent',
      '--junit',
      'out/r.xml',
    ]);

    expect(options.junit, 'out/r.xml');
    expect(parseCliArgs(['test-scenario', 'x']).junit, isNull);
    expect(cliUsage(), contains('--junit <file>'));
  });

  test('test-scenario without --timeout waits 30s for a frame', () {
    final options = parseCliArgs(['test-scenario', 'x', '-a', 'stdio:agent']);

    expect(options.timeout, const Duration(seconds: 30));
  });

  // Флаг полноэкранного режима (tasks 1.3 change `add-cli-tui`; spec
  // codelab-cli «Команда codelab и разбор флагов»; design.md, D4).
  test('--ui selects the interactive mode, line by default', () {
    expect(parseCliArgs([]).ui, UiMode.line);
    expect(parseCliArgs(['--ui', 'line']).ui, UiMode.line);
    final tui = parseCliArgs(['--ui', 'tui', 'hello']);
    expect(tui.ui, UiMode.tui);
    expect(tui.command, CliCommand.repl);
    expect(tui.positional, ['hello']);
  });

  test('--ui tui with -p or -f is a usage error', () {
    for (final args in [
      ['--ui', 'tui', '-p', 'hi'],
      ['--ui', 'tui', '-f', 'x.md'],
    ]) {
      expect(
        () => parseCliArgs(args),
        throwsA(
          isA<UsageError>().having(
            (e) => e.message,
            'message',
            '--ui applies only to the interactive mode',
          ),
        ),
        reason: '$args',
      );
    }
    expect(parseCliArgs(['--ui', 'line', '-p', 'hi']).ui, UiMode.line);
  });

  test('an unknown --ui value is a usage error', () {
    expect(() => parseCliArgs(['--ui', 'full']), throwsA(isA<UsageError>()));
  });

  // Клиентские флаги и необязательный id `provider add` (design.md change
  // `add-provider-setup-ui`, D15, Q13; задача 4.1).
  group('provider add: мастер и клиентские флаги', () {
    test('--preset, --skip-check и --yes разбираются', () {
      final sub = parseCliArgs([
        'provider',
        'add',
        'gw',
        '--preset',
        'custom-openai',
        '--skip-check',
        '--yes',
      ]).subcommand!;

      expect(sub.name, 'add');
      expect(sub.rest, ['gw']);
      expect(sub.option('preset'), 'custom-openai');
      expect(sub.flag('skip-check'), isTrue);
      expect(sub.flag('yes'), isTrue);
    });

    test('без клиентских флагов они выключены', () {
      final sub = parseCliArgs(['provider', 'add', 'gw']).subcommand!;

      expect(sub.option('preset'), isNull);
      expect(sub.flag('skip-check'), isFalse);
      expect(sub.flag('yes'), isFalse);
    });

    test('provider add без id разбирается: мастеру на TTY id не нужен', () {
      final options = parseCliArgs(['provider', 'add']);

      expect(options.command, CliCommand.provider);
      expect(options.subcommand!.name, 'add');
      expect(options.subcommand!.rest, isEmpty);
    });

    test('provider add без id, но с --preset, тоже разбирается', () {
      final sub = parseCliArgs([
        'provider',
        'add',
        '--preset',
        'openai',
      ]).subcommand!;

      expect(sub.rest, isEmpty);
      expect(sub.option('preset'), 'openai');
    });

    test('два слова после add — прежняя ошибка 64 без цитирования', () {
      expect(
        () => parseCliArgs(['provider', 'add', 'a', 'sk-test-leak-0123456789']),
        throwsA(
          isA<UsageError>().having(
            (e) => e.message,
            'message',
            allOf(
              'unknown provider arguments (1)',
              isNot(contains('sk-test-leak')),
            ),
          ),
        ),
      );
    });

    test('remove по-прежнему требует id', () {
      expect(
        () => parseCliArgs(['provider', 'remove']),
        throwsA(
          isA<UsageError>().having(
            (e) => e.message,
            'message',
            'provider remove needs the provider id',
          ),
        ),
      );
    });
  });
}
