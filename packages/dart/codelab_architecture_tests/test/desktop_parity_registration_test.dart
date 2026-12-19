import 'dart:io';

import 'package:test/test.dart';

import 'support/repo_root.dart';

/// Проверяем регистрацию сценариев без запуска Desktop (§21). В отчёте
/// исключённый тегом тест отсутствует, поэтому по нему нельзя отличить
/// ошибочный тег от удаления проверки.
Iterable<String> _tests(String file) {
  final source = File(
    '${repoRoot()}/apps/codelab_desktop/integration_test/${file}_flow_test.dart',
  ).readAsStringSync().replaceAll(RegExp(r'^\s*//[^\n]*', multiLine: true), '');
  return source.split(RegExp(r'\btestWidgets\s*\(')).skip(1);
}

void main() {
  for (final (file, scriptedMode, realSkip) in [
    ('usage_display', 'normal', null),
    ('usage_pane', 'withUsageBudget', 'e2e.isScripted'),
  ]) {
    test('$file reserves scripted-only for the scripted fixture', () {
      final tests = _tests(file);
      String scenario(String mode) => tests.singleWhere(
        (body) => body.contains('CodelabCompatibleStdioAgentMode.$mode,'),
      );
      final fixture = scenario(scriptedMode);
      final real = scenario('withUsage');
      final tag = RegExp(r'\btags\s*:\s*scriptedOnly\b');
      expect(tag.hasMatch(fixture), isTrue, reason: scriptedMode);
      expect(tests.where(tag.hasMatch).length, 1);
      expect(fixture, isNot(contains(RegExp(r'\bskip\s*:'))));
      expect(real, isNot(contains(RegExp(r'\btags\s*:'))));
      final skips = RegExp(r'\bskip\s*:\s*([^,]+),').allMatches(real);
      expect(skips.map((m) => m[1]?.trim()), [if (realSkip != null) realSkip]);
    });
  }

  // Привязка к файлам должна совпадать с таблицей пар ещё до приёмки.
  const files = {
    'agents_modes_settings': ['homeModes'],
    'embedded_provider_settings': ['homeProvider', 'wsReadonly'],
    'mcp_settings': ['homeMcpAdd', 'homeMcpDisable', 'stdioMcp'],
    'onboarding': ['homeOnboarding'],
    'skills_settings': ['homeSkills', 'homeSkillDisable'],
    'connection_profiles': ['wsEnv', 'wsStore'],
    'session_list_load': ['wsReconnect'],
  };
  for (final entry in files.entries) {
    test('${entry.key} registers the expected desktop scenarios', () {
      final tests = _tests(entry.key);
      for (final id in entry.value) {
        final matches = tests.where(
          (body) => body.trimLeft().startsWith('DesktopScenario.$id.title('),
        );
        expect(matches, hasLength(1), reason: id);
        final body = matches.single;
        expect(body, isNot(contains('scriptedOnly')), reason: id);
        if (id.startsWith('home')) {
          expect(
            body,
            contains(RegExp(r'\blocalHome\s*:\s*true\b')),
            reason: id,
          );
          expect(body, isNot(contains('E2eAgentKind.embedded')), reason: id);
        }
      }
    });
  }
}
