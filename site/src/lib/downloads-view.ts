import { repoUrl } from '../site.config';
import type { ReleaseDownloads } from './release-downloads';
import { withBase } from './urls';

/**
 * Платформы подписываются независимо (add-release-downloads D4).
 * Страница передаёт выпуск и префикс сайта, чтобы получить предупреждения
 * и ссылки на соответствующую новость и GitHub. Если выпуска нет, оставляем
 * только ссылку на список выпусков без предположений о режиме подписи.
 */
export function downloadView(
  release: Pick<ReleaseDownloads, 'version' | 'releaseUrl' | 'macos' | 'windows'> | null,
  base: string,
) {
  const warnings: string[] = [];
  if (release?.macos === 'unsigned') {
    warnings.push('Сборки macOS без подписи Developer ID и нотаризации Apple. Gatekeeper может заблокировать запуск.');
  }
  if (release?.windows === 'unsigned') {
    warnings.push('Сборки Windows без подписи Authenticode. SmartScreen может показать предупреждение, а Windows — заблокировать запуск.');
  }
  return {
    releaseUrl: release?.releaseUrl ?? repoUrl + '/releases',
    newsUrl: release ? withBase('news/' + release.version + '/', base) : null,
    warnings,
  };
}
