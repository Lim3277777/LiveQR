import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const languages = ['en', 'ja', 'ko', 'es', 'fr', 'de'];
const file = name => readFileSync(new URL('../' + name, import.meta.url), 'utf8');
const placeholders = text => text.match(/%(?:ld|@)/g) ?? [];

function readCatalog(language) {
  const source = file('Resources/' + language + '.lproj/Localizable.strings');
  const result = new Map();
  for (const line of source.trim().split('\n')) {
    const match = /^("(?:[^"\\]|\\.)*") = ("(?:[^"\\]|\\.)*");$/.exec(line);
    assert.ok(match, language + ' has a malformed entry');
    const key = JSON.parse(match[1]);
    const value = JSON.parse(match[2]);
    assert.ok(!result.has(key), language + ' duplicates ' + key);
    assert.ok(value.trim(), language + ' is missing ' + key);
    assert.deepEqual(placeholders(value), placeholders(key), language + ' changes arguments in ' + key);
    assert.doesNotMatch(value, /wechat|caoliao|微信群|草料/i);
    result.set(key, value);
  }
  return result;
}

test('Cloudflare-only languages have matching, unique entries and safe format arguments', () => {
  const english = readCatalog('en');
  assert.equal(english.get('新建群活码'), 'New QR Code');
  assert.equal(english.get('添加微信群二维码'), 'Add a QR Code');
  for (const required of ['外观与语言','Dock 图标','与访达一致','跟随应用','系统图标设置…','跟随系统','深色','浅色','语言','删除「%@」？','删除选中的 %ld 个二维码？','开通并发布…','核对固定码']) {
    assert.ok(english.has(required), required);
  }
  for (const language of languages.slice(1)) {
    assert.deepEqual([...readCatalog(language).keys()].sort(), [...english.keys()].sort());
  }
});

test('both README entry points work and the English guide uses the public QR interface', () => {
  const readme = file('README.md');
  const [intro, guides] = readme.split('\n## 简体中文\n');
  const [chinese, english] = guides.split('\n## English\n');
  assert.ok(intro.includes('](#简体中文)') && intro.includes('](#english)'));
  for (const guide of [chinese, english]) {
    assert.equal(guide.match(/^### /gm).length, 6);
    assert.match(guide, /\.\/build\.sh/);
    assert.match(guide, /Cloudflare/);
    assert.match(guide, /xxnuo\/serverless-qrcode-hub/);
  }
  assert.doesNotMatch(english, /WeChat|CaoLiao/i);
});
