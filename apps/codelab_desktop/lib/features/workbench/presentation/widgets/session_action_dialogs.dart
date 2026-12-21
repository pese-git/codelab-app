import 'package:fluent_ui/fluent_ui.dart';

import '../../../../l10n/l10n.dart';
import '../../application/sessions_cubit.dart' show SessionActionOutcome;
import '../../application/shell_cubit.dart';

/// Открывает диалог переименования сессии [sessionId] (ключ поля
/// `session-rename-field`; change `add-session-management-actions`, D14).
///
/// Почему функция, а не состояние Cubit: диалог — эфемерный ввод одного
/// пользователя без значения для остального приложения; результат действия
/// приходит исходом [SessionActionOutcome], а исполняет его ядро клиента по
/// `sessionId` без загрузки сессии.
Future<void> showRenameSessionDialog(
  BuildContext context, {
  required CodeLabShellCubit cubit,
  required String sessionId,
  required String currentTitle,
}) => showDialog<void>(
  context: context,
  builder: (_) => RenameSessionDialog(
    cubit: cubit,
    sessionId: sessionId,
    initialTitle: currentTitle,
  ),
);

/// Открывает диалог подтверждения удаления сессии [sessionId]
/// (`session-delete-dialog`; D14).
Future<void> showDeleteSessionDialog(
  BuildContext context, {
  required CodeLabShellCubit cubit,
  required String sessionId,
  required String title,
}) => showDialog<void>(
  context: context,
  builder: (_) =>
      DeleteSessionDialog(cubit: cubit, sessionId: sessionId, title: title),
);

/// Диалог переименования: поле с текущим заголовком и «Rename».
///
/// Почему так: переименование доступно для любой сессии, включая фоновую и
/// занятую ходом, и идёт by-id (spec «Переименование сессии в сайдбаре»).
/// Пустой или пробельный заголовок не отправляется: «Rename» недоступна.
/// Сбой показывается фиксированным InfoBar `session-rename-failed` без текста
/// исключения и путей; заголовок при этом остаётся прежним, диалог — открытым.
///
/// Как использовать: через [showRenameSessionDialog]. Повторное подтверждение
/// во время запроса блокируется; после `await` проверяется `mounted`.
class RenameSessionDialog extends StatefulWidget {
  const RenameSessionDialog({
    required this.cubit,
    required this.sessionId,
    required this.initialTitle,
    super.key,
  });

  final CodeLabShellCubit cubit;
  final String sessionId;
  final String initialTitle;

  @override
  State<RenameSessionDialog> createState() => _RenameSessionDialogState();
}

class _RenameSessionDialogState extends State<RenameSessionDialog> {
  late final TextEditingController _controller;
  var _busy = false;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle)
      ..selection = TextSelection(
        baseOffset: 0,
        extentOffset: widget.initialTitle.length,
      )
      ..addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _canSubmit => !_busy && _controller.text.trim().isNotEmpty;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    final outcome = await widget.cubit.renameSession(
      widget.sessionId,
      _controller.text,
    );
    if (!mounted) return;
    if (outcome == SessionActionOutcome.done) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _failed = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ContentDialog(
      title: Text(l10n.sessionRenameTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_failed) ...[
            InfoBar(
              key: const ValueKey('session-rename-failed'),
              title: Text(l10n.sessionRenameFailed),
              severity: InfoBarSeverity.error,
            ),
            const SizedBox(height: 12),
          ],
          TextBox(
            key: const ValueKey('session-rename-field'),
            controller: _controller,
            placeholder: l10n.sessionRenameFieldPlaceholder,
            autofocus: true,
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        FilledButton(
          key: const ValueKey('session-rename-confirm'),
          onPressed: _canSubmit ? _submit : null,
          child: Text(l10n.sessionRenameConfirm),
        ),
        Button(
          key: const ValueKey('session-rename-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonCancel),
        ),
      ],
    );
  }
}

/// Диалог подтверждения удаления сессии.
///
/// Почему так: удаление необратимо и стирает журнал сессии (spec «Удаление
/// сессии из сайдбара»). Заголовок сессии называется в тексте; фокус по
/// умолчанию — на «Cancel» (`session-delete-cancel`), поэтому Enter удаление не
/// подтверждает: только явный выбор «Delete» (`session-delete-confirm`).
/// Решение «занята ли сессия» принимает агент: его отказ `sessionBusy` — InfoBar
/// `session-delete-busy`, прочий сбой — `session-delete-failed` (без текста
/// исключения и путей); сессия при этом остаётся.
///
/// Как использовать: через [showDeleteSessionDialog].
class DeleteSessionDialog extends StatefulWidget {
  const DeleteSessionDialog({
    required this.cubit,
    required this.sessionId,
    required this.title,
    super.key,
  });

  final CodeLabShellCubit cubit;
  final String sessionId;
  final String title;

  @override
  State<DeleteSessionDialog> createState() => _DeleteSessionDialogState();
}

class _DeleteSessionDialogState extends State<DeleteSessionDialog> {
  var _busy = false;
  SessionActionOutcome? _failure;

  Future<void> _confirm() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failure = null;
    });
    final outcome = await widget.cubit.deleteSession(widget.sessionId);
    if (!mounted) return;
    if (outcome == SessionActionOutcome.done) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _busy = false;
      _failure = outcome;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ContentDialog(
      key: const ValueKey('session-delete-dialog'),
      title: Text(l10n.sessionDeleteTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_failure case final failure?) ...[
            InfoBar(
              key: ValueKey(
                failure == SessionActionOutcome.busy
                    ? 'session-delete-busy'
                    : 'session-delete-failed',
              ),
              title: Text(
                failure == SessionActionOutcome.busy
                    ? l10n.sessionDeleteBusy
                    : l10n.sessionDeleteFailed,
              ),
              severity: failure == SessionActionOutcome.busy
                  ? InfoBarSeverity.warning
                  : InfoBarSeverity.error,
            ),
            const SizedBox(height: 12),
          ],
          Text(l10n.sessionDeleteBody(widget.title)),
        ],
      ),
      actions: [
        Button(
          key: const ValueKey('session-delete-cancel'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonCancel),
        ),
        FilledButton(
          key: const ValueKey('session-delete-confirm'),
          onPressed: _busy ? null : _confirm,
          child: Text(l10n.sessionDeleteConfirm),
        ),
      ],
    );
  }
}
