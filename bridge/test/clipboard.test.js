import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { Clipboard, resolveClipboardBackend } from '../src/clipboard.js';

test('resolveClipboardBackend picks the matching tool for each platform', () => {
  const only = (...names) => (name) => (names.includes(name) ? `/bin/${name}` : null);
  assert.equal(resolveClipboardBackend('darwin', {}, only('pbcopy'))?.name, 'pbcopy');
  assert.equal(resolveClipboardBackend('darwin', {}, only()), null);
  assert.equal(resolveClipboardBackend('win32', {}, only())?.name, 'powershell');
  assert.equal(resolveClipboardBackend('linux', { WAYLAND_DISPLAY: 'wayland-1', DISPLAY: ':0' }, only('wl-copy', 'xclip'))?.name, 'wl-copy');
  assert.equal(resolveClipboardBackend('linux', { DISPLAY: ':0' }, only('wl-copy', 'xclip'))?.name, 'xclip');
  assert.equal(resolveClipboardBackend('linux', { DISPLAY: ':0' }, only('xsel'))?.name, 'xsel');
  assert.equal(resolveClipboardBackend('linux', {}, only()), null);
});

test('Clipboard.write pipes exact UTF-8 text to the backend stdin and reports failures', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 't3wow-clip-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const out = path.join(dir, 'clip.txt');
  const script = path.join(dir, 'clip.cjs');
  fs.writeFileSync(script, "let s = ''; process.stdin.on('data', (d) => (s += d)).on('end', () => require('node:fs').writeFileSync(process.argv[2], s));");
  const clip = new Clipboard({ backend: { name: 'test-clip', cmd: process.execPath, args: [script, out] } });
  assert.equal(clip.describe(), 'test-clip');
  const sample = 'echo "a | b" → ✓\n```bash\nls -la\n```';
  await clip.write(sample);
  assert.equal(fs.readFileSync(out, 'utf8'), sample);

  const fail = path.join(dir, 'fail.cjs');
  fs.writeFileSync(fail, 'process.exit(1);');
  const failing = new Clipboard({ backend: { name: 'fail-clip', cmd: process.execPath, args: [fail] } });
  await assert.rejects(() => failing.write('hi'), /fail-clip failed/);

  const none = new Clipboard({ backend: null });
  assert.equal(none.describe(), null);
  await assert.rejects(() => none.write('hi'), /no clipboard tool/);
});
