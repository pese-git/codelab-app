import 'dart:async';

import 'package:codelab_ui/codelab_ui.dart';
import 'package:fluent_ui/fluent_ui.dart';

import '../../../app/app_scope.dart';
import '../../../app/navigation/navigation_cubit.dart';
import '../../../app/navigation/settings_page.dart';
import '../application/shell_cubit.dart';

// Действия, общие для каркаса (`workbench_shell.dart`) и его панелей
// (`widgets/`). Почему отдельный файл: каркас импортирует панели, и обратный
// импорт ради этих функций замыкал бы цикл.

/// «Configure connection» экрана подключения и баннера соединения: открывает
/// страницу «Connection» (design.md change `add-app-settings-shell`, D6;
/// вместо прежнего диалога подключения). [source] различает вход в журнале:
/// баннер (по умолчанию) или экран без проекта (`add-empty-project-screen`,
/// D5).
void openConnectionSettings(
  BuildContext context, {
  SettingsOpenSource source = SettingsOpenSource.banner,
}) {
  unawaited(
    codeLabDependenciesOf(context).navigationCubit.openSettings(
      page: SettingsPage.connection,
      source: source,
    ),
  );
}

/// Передаёт выбранную команду [action] нужному методу кубита.
///
/// Почему одна функция: палитра Ctrl/Cmd+K и подсказка в композере должны
/// вести себя одинаково (`wire-command-palette`, design.md).
///
/// `/logs` открывает панель Protocol дока ([CodeLabShellCubit.selectCommand]);
/// полноэкранный просмотр логов — кнопка Expand в этой панели (change
/// `redesign-workbench-shell`, D5).
void selectPaletteCommand(
  BuildContext context,
  CodeLabShellCubit cubit,
  CodeLabCommandAction action,
) {
  if (action.source == CodeLabCommandSource.agent) {
    cubit.insertAgentCommand(action);
    return;
  }
  cubit.selectCommand(action);
}
