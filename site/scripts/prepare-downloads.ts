/**
 * Подготовка публичного выпуска перед npm run verify (add-release-downloads, D2).
 * Запускать из site/ с SITE_RELEASE_TAG и новым файлом SITE_RELEASE_FILE.
 * Сетевой доступ нужен только этому шагу. Данные проверяются до записи.
 */
import { writeFileSync } from 'node:fs';
import { isAbsolute } from 'node:path';
import { checkReleaseTag, validateRelease } from '../src/lib/release-downloads.ts';
import { repoUrl } from '../src/site.config.ts';

const maxBytes = 1024 * 1024;

/** Клиент подменяется в тестах. Ограничения распространяются и на чтение тела ответа. */
export async function fetchRelease(tag: string, request: typeof fetch = fetch) {
  checkReleaseTag(tag);
  const url = `https://api.github.com/repos${new URL(repoUrl).pathname}/releases/tags/${tag}`;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15_000);
  try {
    const response = await request(url, {
      redirect: 'error', credentials: 'omit', signal: controller.signal,
    });
    if (!response.ok || response.redirected || !response.body) {
      throw new Error(`Не удалось получить выпуск ${tag} (HTTP ${response.status})`);
    }
    // Размер заголовка не гарантирует размер тела после распаковки.
    const chunks: Uint8Array[] = [];
    let size = 0;
    for await (const chunk of response.body) {
      size += chunk.byteLength;
      if (size > maxBytes) throw new Error('Ответ GitHub превышает 1 МиБ');
      chunks.push(chunk);
    }
    const text = new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks));
    return validateRelease(JSON.parse(text), tag).snapshot;
  } finally {
    clearTimeout(timer);
    controller.abort();
  }
}

if (import.meta.main) {
  const { SITE_RELEASE_TAG: tag, SITE_RELEASE_FILE: file } = process.env;
  if (!tag || !file || !isAbsolute(file)) {
    throw new Error('Укажите SITE_RELEASE_TAG и абсолютный путь SITE_RELEASE_FILE');
  }
  const data = await fetchRelease(tag);
  writeFileSync(file, JSON.stringify(data, null, 2) + '\n', { flag: 'wx' });
}
