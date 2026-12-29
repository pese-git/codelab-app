import 'model_ref.dart';

/// Метаданные модели из одного источника; `null` — источник поля не знает.
///
/// Почему отдельный файл: тип нужен и каталогу (`model_catalog.dart`), и
/// встроенной таблице (`builtin_models.dart`), которую каталог читает; внутри
/// каталога он замыкал бы цикл импортов.
///
/// Как использовать: значения задают конфиг (`providers.<id>.models`) и
/// встроенная таблица, итоговую модель собирает `StaticModelCatalog`.
final class ModelInfo {
  const ModelInfo({
    this.displayName,
    this.contextWindow,
    this.maxOutputTokens,
    this.cost,
    this.supportsImages,
    this.supportsReasoning,
    this.hiddenReasoning,
    this.thinkingMode,
  });

  final String? displayName;
  final int? contextWindow, maxOutputTokens;
  final ModelCost? cost;
  final bool? supportsImages, supportsReasoning, hiddenReasoning;
  final ThinkingMode? thinkingMode;
}
