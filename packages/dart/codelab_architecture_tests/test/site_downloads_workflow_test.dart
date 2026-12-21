// Сборка сайта привязана к опубликованному выпуску (add-release-downloads,
// D5). Сторож проверяет границу между автономной проверкой PR и подготовкой
// публичной статики. Поведение на GitHub подтверждают прогоны 3.4 и 3.6.
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/repo_root.dart';
import 'support/workflow_lines.dart';

WorkflowLines _read(String name) => WorkflowLines.read(
  File(p.join(repoRoot(), '.github', 'workflows', '$name.yml')),
);

void main() {
  test('PR проверяет сайт без API выпусков', () {
    final site = _read('ci').jobs.singleWhere((job) => job.id == 'site');
    expect(
      site.steps.map((step) => step.text('run')),
      contains('npm run verify'),
    );
    expect(site.body.join('\n'), isNot(contains('SITE_RELEASE_')));
    expect(site.body.join('\n'), isNot(contains('prepare-downloads')));
  });

  group('site-downloads.yml', () {
    late WorkflowLines workflow;
    late WorkflowJob job;

    setUp(() {
      workflow = _read('site-downloads');
      job = workflow.jobs.single;
    });

    test('только опубликованный выпуск либо ручной запуск из develop', () {
      expect(workflow.events, {'release', 'workflow_dispatch'});
      expect(workflow.topLevelValue('on', 'release'), 'types: [published]');
      expect(
        workflow.topLevelValue('on', 'workflow_dispatch'),
        contains('tag:'),
      );
      expect(
        job.scalar('if'),
        "github.event_name == 'release' || github.ref == 'refs/heads/develop'",
      );
      expect(
        job.envValue('SITE_RELEASE_TAG'),
        r'${{ github.event.release.tag_name || inputs.tag }}',
      );
      expect(job.steps.first.withValue('ref'), r'${{ github.sha }}');
    });

    test('только чтение без секретов, окружения и доставки на хост', () {
      expect(workflow.topLevelValue('permissions', 'contents'), 'read');
      expect(job.permissions, isEmpty);
      expect(job.environment, isNull);
      expect(job.hasTimeout, isTrue);
      expect(job.steps.first.withValue('persist-credentials'), 'false');
      expect(
        workflow.lines.join('\n'),
        isNot(contains(RegExp(r'\bsecrets\b|github\.token|\bwrite\b'))),
      );
    });

    test('проверка метаданных и сборка обязательны до загрузки dist', () {
      final steps = job.steps;
      expect(
        steps.map(
          (step) => step.uses?.target.split('@').first ?? step.text('run'),
        ),
        [
          'actions/checkout',
          'actions/setup-node',
          'npm ci --ignore-scripts',
          'node scripts/prepare-downloads.ts',
          'npm run verify',
          'actions/upload-artifact',
        ],
      );
      expect(steps[1].withValue('node-version-file'), 'site/.nvmrc');
      expect(
        job.body.map((line) => line.trim()),
        contains('working-directory: site'),
      );
      expect(job.envValue('SITE_URL'), 'https://codelab.openidealab.com');
      expect(job.envValue('SITE_BASE'), '/');
      expect(job.scalar('continue-on-error'), isNull);
      for (final step in steps) {
        expect(step.text('continue-on-error'), isNull);
        expect(step.text('if'), isNull);
      }
      for (final step in steps.skip(3).take(2)) {
        expect(
          step.envValue('SITE_RELEASE_FILE'),
          r'${{ runner.temp }}/downloads.json',
        );
      }
    });

    test('у каждого запуска свой артефакт сайта с тегом и SHA', () {
      expect(
        workflow.topLevelValue('concurrency', 'group'),
        contains('github.run_id'),
      );
      final upload = job.steps.last;
      expect(
        upload.withValue('name'),
        r'site-${{ env.SITE_RELEASE_TAG }}-${{ github.sha }}-${{ github.run_id }}-${{ github.run_attempt }}',
      );
      expect(upload.withValue('path'), 'site/dist/');
      expect(upload.withValue('if-no-files-found'), 'error');
    });
  });
}
