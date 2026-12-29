#!/usr/bin/env node
// Renders scripts/demo-video/render.html deterministically into a crisp 1280x720 24fps MP4
// and poster PNG using headless Microsoft Edge (CDP) + ffmpeg. Zero npm dependencies.

import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..', '..');
const htmlPath = path.join(__dirname, 'render.html');
const outDir = path.join(repoRoot, 'docs', '_content', 'litlink', 'assets');
const outMp4 = path.join(outDir, 'demo.mp4');
const outPoster = path.join(outDir, 'demo-poster.png');

const EDGE_CANDIDATES = [
  '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
  '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  'chromium',
  'google-chrome',
];
const browserBin = EDGE_CANDIDATES.find((p) => p.startsWith('/') ? fs.existsSync(p) : false);
if (!browserBin) {
  console.error('No Chromium/Edge binary found');
  process.exit(1);
}

fs.mkdirSync(outDir, { recursive: true });
const profileDir = fs.mkdtempSync(path.join(os.tmpdir(), 'litlink-edge-'));
const port = 19222 + Math.floor(Math.random() * 500);

const edge = spawn(browserBin, [
  '--headless=new',
  '--disable-gpu',
  '--no-first-run',
  '--no-default-browser-check',
  '--window-size=1280,720',
  `--user-data-dir=${profileDir}`,
  `--remote-debugging-port=${port}`,
  `file://${htmlPath}`,
], { stdio: 'ignore' });

async function waitForTarget() {
  for (let i = 0; i < 60; i++) {
    try {
      const res = await fetch(`http://127.0.0.1:${port}/json/list`);
      const list = await res.json();
      const page = list.find((t) => t.type === 'page' && t.webSocketDebuggerUrl);
      if (page) return page.webSocketDebuggerUrl;
    } catch {}
    await new Promise((r) => setTimeout(r, 150));
  }
  throw new Error('Timed out waiting for headless browser CDP');
}

function connectCdp(wsUrl) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(wsUrl);
    let nextId = 1;
    const inflight = new Map();
    ws.addEventListener('open', () => {
      resolve({
        send(method, params = {}) {
          const id = nextId++;
          return new Promise((res, rej) => {
            inflight.set(id, { res, rej });
            ws.send(JSON.stringify({ id, method, params }));
          });
        },
        close() { ws.close(); },
      });
    });
    ws.addEventListener('message', (ev) => {
      const msg = JSON.parse(ev.data);
      if (msg.id && inflight.has(msg.id)) {
        const { res, rej } = inflight.get(msg.id);
        inflight.delete(msg.id);
        if (msg.error) rej(new Error(msg.error.message));
        else res(msg.result);
      }
    });
    ws.addEventListener('error', reject);
  });
}

try {
  const wsUrl = await waitForTarget();
  const cdp = await connectCdp(wsUrl);
  await cdp.send('Page.enable');
  await cdp.send('Runtime.enable');
  await cdp.send('Emulation.setDeviceMetricsOverride', {
    width: 1280,
    height: 720,
    deviceScaleFactor: 1,
    mobile: false,
  });

  // Ensure renderAt is loaded
  for (let i = 0; i < 40; i++) {
    const chk = await cdp.send('Runtime.evaluate', { expression: 'typeof window.renderAt', returnByValue: true });
    if (chk.result?.value === 'function') break;
    await new Promise((r) => setTimeout(r, 100));
  }

  const totalRes = await cdp.send('Runtime.evaluate', { expression: 'window.TOTAL_SECONDS', returnByValue: true });
  const totalSec = Number(totalRes.result.value);
  const fps = 24;
  const totalFrames = Math.ceil(totalSec * fps);
  console.log(`Rendering ${totalFrames} frames (${totalSec}s @ ${fps}fps) -> ${outMp4}`);

  // Spawn ffmpeg reading raw PNG stream from stdin
  const ffmpeg = spawn('ffmpeg', [
    '-y',
    '-f', 'image2pipe',
    '-vcodec', 'png',
    '-framerate', String(fps),
    '-i', '-',
    '-c:v', 'libx264',
    '-preset', 'slow',
    '-crf', '22',
    '-pix_fmt', 'yuv420p',
    '-movflags', '+faststart',
    outMp4,
  ], { stdio: ['pipe', 'inherit', 'pipe'] });

  let ffmpegErr = '';
  ffmpeg.stderr.on('data', (d) => { ffmpegErr += d.toString(); });

  const previewFrames = new Set([
    Math.floor(4.2 * fps),
    Math.floor(12.5 * fps),
    Math.floor(20.5 * fps),
    Math.floor(28.5 * fps),
    Math.floor(35.0 * fps),
  ]);
  const posterFrame = Math.floor(20.5 * fps);
  const previewDir = path.join(os.tmpdir(), 'litlink-demo-previews');
  fs.mkdirSync(previewDir, { recursive: true });

  for (let f = 0; f < totalFrames; f++) {
    const t = f / fps;
    const evalRes = await cdp.send('Runtime.evaluate', {
      expression: `window.renderAt(${t.toFixed(4)}); document.getElementById('c').toDataURL('image/png').slice(22);`,
      returnByValue: true,
    });
    const pngBuf = Buffer.from(evalRes.result.value, 'base64');

    if (f === posterFrame) {
      fs.writeFileSync(outPoster, pngBuf);
    }
    if (previewFrames.has(f)) {
      fs.writeFileSync(path.join(previewDir, `frame_${f}.png`), pngBuf);
    }

    if (!ffmpeg.stdin.write(pngBuf)) {
      await new Promise((r) => ffmpeg.stdin.once('drain', r));
    }
    if (f % 120 === 0 || f === totalFrames - 1) {
      console.log(`  frame ${f + 1}/${totalFrames} (${t.toFixed(1)}s)`);
    }
  }

  ffmpeg.stdin.end();
  const code = await new Promise((resolve) => ffmpeg.on('close', resolve));
  cdp.close();
  if (code !== 0) {
    console.error('ffmpeg failed:\n' + ffmpegErr);
    process.exit(code);
  }
  const sz = fs.statSync(outMp4).size;
  console.log(`Done! ${outMp4} (${(sz / 1024).toFixed(1)} KiB), poster: ${outPoster}`);
  console.log(`Preview frames saved in ${previewDir}`);
} finally {
  edge.kill('SIGKILL');
  fs.rmSync(profileDir, { recursive: true, force: true });
}
