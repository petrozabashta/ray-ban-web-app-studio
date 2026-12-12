import { readFileSync, readdirSync } from 'node:fs';
import { join, resolve } from 'node:path';

const appRoot = resolve('ios/FrameLoop');
const catalogPath = join(appRoot, 'Localizable.xcstrings');
const sourcePath = join(appRoot, 'Sources');

let catalog;
try {
  catalog = JSON.parse(readFileSync(catalogPath, 'utf8'));
} catch (error) {
  throw new Error(`Invalid String Catalog JSON: ${error.message}`);
}

if (catalog.sourceLanguage !== 'ru' || !catalog.strings) {
  throw new Error('String Catalog must declare Russian as its source language.');
}

for (const [key, entry] of Object.entries(catalog.strings)) {
  for (const locale of ['en', 'ru', 'de']) {
    const value = entry.localizations?.[locale]?.stringUnit?.value;
    if (typeof value !== 'string' || value.trim() === '') {
      throw new Error(`Missing ${locale} translation for "${key}".`);
    }
  }
}

const datErrorFormat = catalog.strings['DAT error: %@'];
for (const locale of ['en', 'ru', 'de']) {
  const value = datErrorFormat?.localizations?.[locale]?.stringUnit?.value;
  if (typeof value !== 'string' || !value.includes('%@')) {
    throw new Error(`DAT error format is missing the %@ placeholder for ${locale}.`);
  }
}

const sourceStrings = new Set();
const stringLiteral = /"([^"\n]*)"/g;
for (const fileName of readdirSync(sourcePath).filter((name) => name.endsWith('.swift'))) {
  const contents = readFileSync(join(sourcePath, fileName), 'utf8');
  for (const [, value] of contents.matchAll(stringLiteral)) {
    if (/[А-Яа-яЁё]/.test(value)) sourceStrings.add(value);
  }
}

const missing = [...sourceStrings].filter((value) => !(value in catalog.strings));
if (missing.length > 0) {
  throw new Error(`Missing String Catalog keys:\n${missing.map((value) => `- ${value}`).join('\n')}`);
}

console.log(`Validated ${Object.keys(catalog.strings).length} EN/RU/DE entries and ${sourceStrings.size} Swift string keys.`);
