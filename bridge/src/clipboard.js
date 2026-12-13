// Write plain text to the desktop clipboard:
//   Linux (Wayland): wl-copy
//   Linux (X11):     xclip -selection clipboard, else xsel --clipboard --input
//   macOS:           pbcopy
//   Windows:         PowerShell Set-Clipboard (UTF-8 stdin)

import { spawn } from 'node:child_process';
import { which } from './voice.js';
import { POWERSHELL } from './windows.js';

const LINUX_BACKENDS = {
  'wl-copy': (cmd) => ({ name: 'wl-copy', cmd, args: [] }),
  xclip: (cmd) => ({ name: 'xclip', cmd, args: ['-selection', 'clipboard'] }),
  xsel: (cmd) => ({ name: 'xsel', cmd, args: ['--clipboard', '--input'] }),
};

export function resolveClipboardBackend(platform = process.platform, env = process.env, find = which) {
  if (platform === 'darwin') {
    const cmd = find('pbcopy');
    return cmd ? { name: 'pbcopy', cmd, args: [] } : null;
  }
  if (platform === 'win32') {
    return {
      name: 'powershell',
      cmd: POWERSHELL,
      args: [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        '[Console]::InputEncoding = [System.Text.Encoding]::UTF8; Set-Clipboard -Value ([Console]::In.ReadToEnd())',
      ],
      windowsHide: true,
    };
  }
  const order = env.WAYLAND_DISPLAY
    ? ['wl-copy', 'xclip', 'xsel']
    : env.DISPLAY
      ? ['xclip', 'xsel', 'wl-copy']
      : ['wl-copy', 'xclip', 'xsel'];
  for (const name of order) {
    const cmd = find(name);
    if (cmd) return LINUX_BACKENDS[name](cmd);
  }
  return null;
}

export class Clipboard {
  constructor({ log = () => {}, backend = undefined, timeoutMs = 5000 } = {}) {
    this.log = log;
    this.backendOverride = backend;
    this.timeoutMs = timeoutMs;
  }

  backend() {
    if (this.backendOverride !== undefined) return this.backendOverride;
    return resolveClipboardBackend();
  }

  describe() {
    return this.backend()?.name || null;
  }

  write(text) {
    const b = this.backend();
    if (!b) return Promise.reject(new Error('no clipboard tool found on this system'));
    const value = String(text ?? '');
    return new Promise((resolve, reject) => {
      let settled = false;
      const done = (err) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        if (err) reject(err);
        else resolve();
      };
      // stdout and stderr stay ignored: wl-copy and xclip fork a clipboard holder
      // that inherits open pipes, which would keep Node waiting on 'close'.
      const child = spawn(b.cmd, b.args, {
        stdio: ['pipe', 'ignore', 'ignore'],
        windowsHide: Boolean(b.windowsHide),
      });
      const timer = setTimeout(() => {
        try {
          child.kill('SIGTERM');
        } catch {}
        done(new Error(`${b.name} timed out`));
      }, this.timeoutMs);
      timer.unref?.();
      child.on('error', (err) => done(new Error(`${b.name}: ${err.message}`)));
      child.on('exit', (code, signal) => {
        if (code === 0) done();
        else done(new Error(`${b.name} failed (${signal || `exit ${code}`})`));
      });
      child.stdin.on('error', () => {});
      child.stdin.end(value, 'utf8');
    });
  }
}
