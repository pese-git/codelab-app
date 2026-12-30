import 'dart:convert';

import '../commands/command_line.dart';
import '../commands/command_template.dart';
import '../commands/expand_command.dart';
import '../commands/slash_command.dart';
import '../host/services.dart';
import '../llm/messages.dart';
import '../loop/agent_events.dart';
import '../session/session_writer.dart';
import '../skills/active_skills.dart' as active;
import '../skills/skill_catalog.dart';
import '../skills/skill_commands.dart';
import '../skills/skill_invocation.dart';
import '../skills/skills_config.dart' show SkillsConfig;
import '../util/logger.dart';

/// Строит сообщение пользователя из промпта и раскрывает в нём шаблон команды
/// или навык `/skill:<имя>` (changes `add-agent-project-files`, D8, и
/// `add-agent-skills`, D8, D18).
///
/// Почему отдельно от `RootSession`: раскрытие зависит только от шаблонов,
/// снимка навыков и журнала, а с ходом, отменой и режимами не связано.
///
/// Для чего: единственное место, где набранная команда становится текстом для
/// модели; запись журнала получает `command`, чтобы клиент показал набранное.
///
/// Как использовать: сессия создаёт его один раз, когда писатель журнала уже
/// есть, и зовёт [expand] в начале хода модели — после разбора встроенных
/// команд. [activeSkills] отдаётся ещё и инструменту `skill`.
final class SessionPromptExpander {
  SessionPromptExpander({
    required SessionId sessionId,
    required List<CommandTemplate> templates,
    required SkillCatalog skills,
    required SkillsConfig skillsConfig,
    required SessionWriter writer,
    required AgentCoreServices services,
    required Logger logger,
  }) : _sessionId = sessionId,
       _templates = List.unmodifiable(templates),
       _skills = skills,
       _skillsConfig = skillsConfig,
       _writer = writer,
       _services = services,
       _logger = logger;

  final SessionId _sessionId;

  /// Шаблоны сессии: строятся при открытии и не меняются до закрытия (D7
  /// change `add-agent-project-files`).
  final List<CommandTemplate> _templates;
  final SkillCatalog _skills;
  final SkillsConfig _skillsConfig;
  final SessionWriter _writer;
  final AgentCoreServices _services;
  final Logger _logger;

  /// Сообщение пользователя; команда разворачивается здесь, до записи в
  /// журнал, поэтому ACP, встроенный режим и CLI ведут себя одинаково (D8
  /// change `add-agent-project-files`).
  ///
  /// Разбирается только первый текстовый блок: сначала навык, потом шаблон.
  /// Развёрнутый текст идёт первым, остальные блоки — после него в исходном
  /// порядке. В лог не пишутся аргументы: пользователь мог вставить туда
  /// секрет (D14 того же change, §16).
  UserMessage expand(List<ContentBlock> content) {
    final index = content.indexWhere((block) => block is TextContent);
    if (index >= 0) {
      final typed = (content[index] as TextContent).text;
      if (_expandSkill(typed) case final expanded?) {
        return _expanded(content, index, expanded.text, expanded.command);
      }
      if (expandCommand(typed, _templates) case Expanded(
        :final text,
        :final command,
      )) {
        final message = _expanded(content, index, text, command);
        _logger.log(
          LogLevel.info,
          'command.expanded',
          fields: {
            'session_id': _sessionId.value,
            'name': command.name,
            'source': command.source,
            'args_bytes': utf8.encode(command.args).length,
          },
        );
        return message;
      }
    }
    return UserMessage(content, timestamp: _services.clock.now());
  }

  /// Сообщение с [text] вместо набранного блока [index]; запись журнала
  /// получит [command].
  UserMessage _expanded(
    List<ContentBlock> content,
    int index,
    String text,
    CommandRef command,
  ) {
    final message = UserMessage([
      TextContent(text),
      for (final (i, block) in content.indexed)
        if (i != index) block,
    ], timestamp: _services.clock.now());
    _writer.noteCommand(message, command);
    return message;
  }

  /// Активные навыки по журналу сессии на этот момент (D15, D18 change
  /// `add-agent-skills`): ими пользуются инструмент `skill` и команда `/skill:`
  /// для повтора.
  List<active.ActiveSkill> activeSkills() =>
      active.activeSkills(_writer.snapshot, _skills, _skillsConfig);

  /// Разворачивает `/skill:<name> <args>` (design.md change
  /// `add-agent-skills`, D8, D18; agent-skills «Команды навыков»,
  /// «Повторная активация»).
  ///
  /// Порядок разбора: встроенные и неизвестные слова уже отобрал
  /// `BuiltinCommands.match`, здесь остаётся слово `skill:<name>` существующего
  /// навыка с `user-invocable`. С шаблоном оно не пересекается: в имени шаблона
  /// нет `:`.
  /// Если навык активен и содержимое совпало — вместо блока короткая строка
  /// повтора. В лог идут имя, способ и размер ввода; тело и аргументы — нет
  /// (D13, §16).
  ({String text, CommandRef command})? _expandSkill(String typed) {
    final line = parseCommandLine(typed);
    if (line == null || !line.word.startsWith(skillCommandPrefix)) {
      return null;
    }
    final skill = _skills.skill(line.word.substring(skillCommandPrefix.length));
    if (skill == null || !skill.userInvocable) {
      return null;
    }
    final invocation = invokeSkill(skill, line.raw);
    final repeated = activeSkills().any(
      (a) => a.name == skill.name && a.full && a.content == invocation.content,
    );
    _logger.log(
      LogLevel.info,
      'skill.activated',
      fields: {
        'session_id': _sessionId.value,
        'name': skill.name,
        'via': 'command',
        'repeated': repeated,
      },
    );
    _logger.log(
      LogLevel.info,
      'command.expanded',
      fields: {
        'session_id': _sessionId.value,
        'name': skill.name,
        'source': SlashCommandSource.skill.wire,
        'args_bytes': utf8.encode(line.raw).length,
      },
    );
    return (
      text: repeated ? invocation.repeat : invocation.full,
      command: CommandRef(
        source: SlashCommandSource.skill.wire,
        name: skill.name,
        args: line.raw,
      ),
    );
  }
}
