import assert from 'node:assert/strict';
import test from 'node:test';
import {readFileSync} from 'node:fs';
import {Script, runInNewContext} from 'node:vm';

const html = readFileSync(new URL('../Resources/Web/dist/admin.html', import.meta.url), 'utf8');
const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]);
test('admin scripts parse and a QR image stays paired with its decoded URL', () => {
  for (const script of scripts) new Script(script);
  const code = scripts.at(-1);
  const elements = {};
  const env = {elements, URL, showAlert() {}};
  const names = ['validWebLink','updateCreateTargetLock','updateEditTargetLock','applyCreateDecodeResult','applyEditDecodeResult'];
  for (const name of names) {
    const start = code.indexOf('    function ' + name + '(');
    assert.ok(start >= 0);
    runInNewContext(code.slice(start, code.indexOf('\n    }', start) + 6), env);
  }
  const text = 'https://example.org/signup';
  assert.equal(env.validWebLink(text), true);
  for (const bad of ['text','https://user:secret@example.org','file:///tmp/','https://example.org/a b']) {
    assert.equal(env.validWebLink(bad),false);
  }
  for (const form of ['create','edit']) {
    const key = form === 'create' ? 'Create' : 'Edit';
    for (const suffix of ['target','qr-code-data','wechat']) elements[form + '-' + suffix] = {};
    const prefix = form === 'edit' ? 'edit-' : '';
    elements[prefix + 'decoded-text'] = {};
    elements[prefix + 'qr-result'] = {classList:{remove() {}}};
    env['apply' + key + 'DecodeResult']({text,dataUrl:'image'});
    const box = elements[form + '-wechat'];
    const target = elements[form + '-target'];
    assert.ok(box.checked && target.readOnly);
    box.checked = false;
    env['update' + key + 'TargetLock']();
    assert.equal(target.readOnly,false);
    target.value = 'https://example.org/other';
    box.checked = true;
    env['update' + key + 'TargetLock']();
    assert.equal(target.value,text);
    assert.equal(target.readOnly,true);
  }
});
