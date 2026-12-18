import 'package:codelab_client_core/codelab_client_core.dart';

import '../../cli_args.dart';
import '../../profiles/profile_arg.dart';
import '../../session_setup.dart';
import '../repl_command.dart';

/// `/profile [id [--confirm]]` — текущий профиль или подключение к другому: id из
/// `profiles.json` или форма значения `--agent` (design.md, D7).
final class ProfileCommand implements ReplCommand {
  const ProfileCommand();

  @override
  String get name => 'profile';

  @override
  String get usage => '/profile [id [--confirm]]';

  @override
  String get description =>
      'show or switch profiles; --confirm discards active work';

  @override
  Future<void> run(ReplContext context, List<String> args) async {
    if (args.isEmpty) {
      final profile = context.profile;
      // `label` профиля из `--agent` — исходная командная строка; в скобках
      // его нет (D3), а описание stdio — команда и число аргументов (D1, D2).
      final label = isLabelFromAgentValue(profile.label)
          ? ''
          : ' (${profile.label})';
      final description = switch (profile) {
        StdioProfile() => 'stdio ${describeProfile(profile)}',
        // Только origin: query и userinfo несут секреты (требование «Адрес
        // WebSocket-профиля в выводе CLI» change `add-provider-setup-ui`).
        WebSocketProfile() => describeProfile(profile),
        EmbeddedProfile(:final hostProfile) => 'embedded $hostProfile',
      };
      context.say('Profile ${profile.id}$label: $description');
      return;
    }
    final confirmed = args.length == 2 && args.last == '--confirm';
    if ((!confirmed && args.length != 1) || args.first == '--confirm') {
      context.say('Usage: $usage');
      return;
    }
    final ConnectionProfile profile;
    try {
      profile = await context.resolveProfile(args.first);
    } on UsageError catch (error) {
      context.say(error.message);
      return;
    }
    // Открытая, но неактивная сессия тоже может ждать ответа на запрос
    // разрешения. Проверяем все сессии после асинхронного чтения профиля.
    if (!confirmed &&
        !profile.sameWorkspaceAs(context.profile) &&
        (context.hasDraft || _hasWork(context.workspace))) {
      context.say(
        'Switching workspaces will discard local session state, queued prompts, '
        'pending approvals and unsent input. Remote work may continue. '
        'To switch, repeat /profile <id> --confirm.',
      );
      return;
    }
    await context.switchProfile(profile);
  }

  bool _hasWork(ClientWorkspace workspace) {
    for (final summary in workspace.current.sessions) {
      final view = workspace.session(summary.id)?.current;
      if (view != null &&
          (view.status.isBusy ||
              view.queue.isNotEmpty ||
              view.pendingApprovals.isNotEmpty)) {
        return true;
      }
    }
    return false;
  }
}
