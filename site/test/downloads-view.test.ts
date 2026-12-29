import { describe, expect, it } from 'vitest';
import { downloadView } from '../src/lib/downloads-view';
import { repoUrl } from '../src/site.config';

describe('Объявление выпуска на странице загрузок (D1, D4)', () => {
  it('при пустой коллекции новостей нет версии и прямых ссылок', () => {
    expect(downloadView(null, '/demo/')).toEqual({
      releaseUrl: repoUrl + '/releases',
      newsUrl: null,
      warnings: [],
    });
  });

  it.each([
    ['signed', 'signed', false, false],
    ['unsigned', 'signed', true, false],
    ['signed', 'unsigned', false, true],
    ['unsigned', 'unsigned', true, true],
  ] as const)('macOS %s и Windows %s', (macos, windows, apple, microsoft) => {
    const releaseUrl = repoUrl + '/releases/tag/v1.2.3-beta.1';
    const view = downloadView({ version: '1.2.3-beta.1', releaseUrl, macos, windows }, '/demo/');
    expect(view.newsUrl).toBe('/demo/news/1.2.3-beta.1/');
    expect(view.releaseUrl).toBe(releaseUrl);
    const text = view.warnings.join(' ');
    for (const word of ['Developer ID', 'Gatekeeper', 'нотаризац']) {
      expect(text.includes(word)).toBe(apple);
    }
    for (const word of ['Authenticode', 'SmartScreen']) {
      expect(text.includes(word)).toBe(microsoft);
    }
  });
});
