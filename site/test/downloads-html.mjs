// Запускается через node --test после сборки Astro. Проверяем готовые ссылки
// в HTML без JavaScript, в том числе при SITE_BASE=/codelab-app/ (D1–D4).
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { test } from 'node:test';
import { withBase } from '../src/lib/urls.ts';

const base = '/' + (process.env.SITE_BASE ?? '').trim().replace(/^\/+|\/+$/g, '');
const html = (path) => readFileSync('dist/' + path + 'index.html', 'utf8');
const links = (page) => [...page.matchAll(/<a\b[^>]*\shref="([^"]+)"/g)].map((match) => match[1]);
const path = withBase('downloads/', base);

test('С первого экрана и из установки доступны загрузки, старые якоря сохранены', () => {
  const home = links(html(''));
  assert.ok(home.filter((url) => url === path).length >= 2);
  assert.ok(home.includes(withBase('docs/user/run-from-source/', base)));
  const guide = html('docs/user/run-from-source/');
  for (const id of ['2-сборка-cli-и-агента', '4-запуск-app']) assert.ok(guide.includes('id="' + id + '"'));
});

for (const [page, product] of [['app', 'desktop'], ['cli', 'cli'], ['agent', 'agent']]) {
  test('Страница ' + page + ' ведёт к своему разделу загрузок', () => {
    assert.ok(links(html('features/' + page + '/')).includes(path + '#' + product));
  });
}

test('Статические разделы, файлы и предупреждения соответствуют выбранному выпуску', async () => {
  const page = html('downloads/');
  const { loadReleaseDownloads } = await import('../src/lib/release-downloads.ts');
  const versions = readdirSync('dist/news', { withFileTypes: true }).filter((f) => f.isDirectory()).map((f) => f.name);
  const release = loadReleaseDownloads(versions);
  const urls = links(page);
  const files = urls.filter((href) => href.includes('/releases/download/'));
  if (!release) {
    assert.deepEqual(files, []);
    assert.ok(urls.includes('https://github.com/pese-git/codelab-app/releases'));
    return;
  }
  assert.equal(new Set(files).size, 14);
  assert.ok(urls.includes(release.checksumsUrl));
  assert.ok(urls.includes(release.releaseUrl));
  assert.ok(urls.includes(withBase('news/' + release.version + '/', base)));
  assert.equal(page.includes('Pre-release'), release.prerelease);
  assert.equal(page.includes('Gatekeeper'), release.macos === 'unsigned');
  assert.equal(page.includes('SmartScreen'), release.windows === 'unsigned');
  // При переходе на якорь продукта верх страницы уже вне поля зрения.
  for (const id of ['desktop', 'cli', 'agent']) {
    const product = page.split('id="' + id + '"')[1]?.split('</section>')[0];
    assert.ok(product, id);
    for (const [os, warning, mode] of [
      ['macOS', 'Gatekeeper', release.macos],
      ['Windows', 'SmartScreen', release.windows],
    ]) {
      const platform = product.split('>' + os + '</h3>')[1]?.split('<h3')[0];
      assert.ok(platform && links(platform).length, id + ' ' + os);
      const beforeFiles = platform.split('<a ')[0];
      assert.equal(beforeFiles.includes(warning), mode === 'unsigned', id + ' ' + warning);
    }
  }
  for (const { product, url } of release.files) {
    const section = page.split('id="' + product + '"')[1]?.split('</section>')[0];
    assert.ok(section && links(section).includes(url), product + ' ' + url);
  }
});
