#!/usr/bin/env bash
# Запуск приёмки app в CI с независимой проверкой итоговой сводки раннера.
#
# Почему: код выхода `melos run` через `tee` и оболочки Windows не всегда
# доходил до шага (прогон с 22 упавшими файлами был зелёным), а проверка
# только строк `FAILED` пропускала прогон, оборванный до сводки. Раньше
# строгую проверку имел лишь Linux-workflow; macOS и Windows отставали
# (`tool/e2e/run_app_e2e.dart` печатает сводку одинаково на всех ОС).
#
# Для чего: единственное место критерия полной приёмки (add-linux-e2e-ci, D2)
# для `app-e2e-{linux,macos,windows}.yml`: сводка есть, нет FAILED и SKIPPED
# (код 79: файл не запустил ни одного теста), есть хотя бы один PASSED, код
# выхода melos равен 0. Строки `PASSED|FAILED|SKIPPED` в выводе самих тестов
# не учитываются: берётся только хвост после маркера `== Summary`.
#
# Как использовать: из корня репозитория в шаге с `shell: bash`:
#   tool/e2e/ci_run_app_e2e.sh test:e2e:app:<ос>
# Таблицу итогов в Step Summary пишет сам раннер (GITHUB_STEP_SUMMARY).
set -uo pipefail

script="${1:?usage: ci_run_app_e2e.sh <melos-script>}"
log="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/app-e2e.log"

# Без `|| rc=$?` pipefail оборвал бы скрипт на строке прогона до проверок
# сводки; код melos сохраняется и проверяется последним.
rc=0
fvm dart run melos run "$script" 2>&1 | tee "$log" || rc=$?

summary=$(sed -n '/^== Summary$/,$p' "$log")
if [ -z "$summary" ]; then
  echo '::error::нет сводки раннера (== Summary): прогон не дошёл до конца'
  exit 1
fi
if grep -q '^FAILED integration_test/' <<<"$summary"; then
  echo '::error::есть упавшие файлы app e2e (см. сводку выше)'
  exit 1
fi
skipped=$(grep -c '^SKIPPED integration_test/' <<<"$summary" || true)
if [ "$skipped" -gt 0 ]; then
  echo "::error::$skipped файл(ов) не запустили ни одного теста (код 79, SKIPPED)"
  exit 1
fi
if ! grep -q '^PASSED integration_test/' <<<"$summary"; then
  echo '::error::ни один файл не прошёл (нулевой прогон)'
  exit 1
fi
if [ "$rc" -ne 0 ]; then
  echo "::error::melos вернул $rc при чистой сводке"
  exit "$rc"
fi
