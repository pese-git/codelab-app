import 'package:freezed_annotation/freezed_annotation.dart';

part 'prompt_turn_id.freezed.dart';

/// Идентификатор хода промпта, уникальный в экземпляре приложения.
///
/// Почему отдельный файл: его используют и модели сессии
/// (`domain_models.dart`), и снимок терминала (`terminal_output.dart`),
/// который входит в сессию; внутри моделей он замыкал бы цикл импортов.
///
/// Как использовать: выдаёт `AcpClientApplication` (счётчик `turn-N`) в начале
/// хода; остальные только сравнивают.
@freezed
sealed class PromptTurnId with _$PromptTurnId {
  const PromptTurnId._();

  const factory PromptTurnId(String value) = _PromptTurnId;
}
