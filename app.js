/* DualCam web — grava 9:16 e 16:9 ao mesmo tempo, a partir de uma única câmera.
 * Como funciona: a câmera vai para um <video>; a cada quadro desenhamos dois recortes
 * em dois <canvas>; cada canvas vira um fluxo (captureStream) gravado por um MediaRecorder,
 * com o mesmo áudio do microfone. */
'use strict';
(() => {
  const $ = (id) => document.getElementById(id);
  const els = {};
  [
    'app', 'viewfinder', 'video', 'zebra', 'grid', 'dimCanvas', 'frameV', 'chipV', 'band', 'chipH',
    'level', 'histogram', 'histCanvas', 'focusMarker', 'topbar', 'recbar', 'torchBtn', 'formatPill', 'fmtRes', 'fmtFps',
    'fmtCodec', 'settingsBtn', 'meter', 'timerText', 'fpsPill', 'fpsText', 'miniPreview', 'miniSlot', 'hint', 'shortcuts',
    'tileEV', 'tileEVv', 'tileWB', 'tileWBv', 'tilePro', 'controls', 'zoom', 'modes', 'idleBottom', 'recBottom', 'galleryBtn',
    'recordBtn', 'flipBtn', 'snapBtn', 'stopBtn', 'lockBtn', 'pro', 'proClose', 'proTabs', 'proManual', 'proValue', 'proUnit',
    'proAuto', 'ruler', 'proNote', 'review', 'reviewTitle', 'reviewItems', 'reviewSave', 'reviewGallery', 'reviewClose',
    'settings', 'resNote', 'srcInfo', 'openLogs', 'logs', 'logText', 'copyLogs', 'gallery', 'galleryList', 'clearAll',
    'start', 'startBtn', 'installTip', 'startError', 'toast', 'flash'
  ].forEach((id) => { els[id] = $(id); });

  // ---------------------------------------------------------------- Log
  const logLines = [];
  function log(msg) {
    const line = `[${new Date().toTimeString().slice(0, 8)}] ${msg}`;
    logLines.push(line);
    if (logLines.length > 800) logLines.shift();
    console.log(line);
    if (!els.logs.hidden) els.logText.textContent = logLines.join('\n');
  }
  window.addEventListener('error', (e) => log('ERRO JS: ' + e.message));
  window.addEventListener('unhandledrejection', (e) => log('ERRO (promise): ' + ((e.reason && e.reason.message) || e.reason)));

  // ---------------------------------------------------------------- Ajustes
  const DEFAULTS = {
    mode: 'dual', resolution: 1080, fps: 30, quality: 'std', request4k: false, mirrorFront: true,
    bandStart: 0.5, grid: true, level: true, zebra: false, histogram: false
  };
  const settings = (() => {
    try { return Object.assign({}, DEFAULTS, JSON.parse(localStorage.getItem('dualcam.settings') || '{}')); }
    catch (e) { return Object.assign({}, DEFAULTS); }
  })();
  // v2: 4K deixou de ser o padrão (no Safari do iPhone ele causa atraso na imagem).
  if (settings.v !== 2) { settings.request4k = false; settings.v = 2; }
  function saveSettings() {
    try { localStorage.setItem('dualcam.settings', JSON.stringify(settings)); } catch (e) { /* sem armazenamento */ }
  }

  // ---------------------------------------------------------------- Estado
  const state = {
    stream: null, track: null, caps: {}, facing: 'environment',
    srcW: 0, srcH: 0, vfW: 0, vfH: 0,
    pan: Number(settings.bandStart), bandLocked: false,
    recording: false, outputs: [], startTime: 0, timerId: 0, mime: '', sessionId: 0, thumb: null,
    frameCount: 0, fpsCount: 0, fpsTime: 0, fpsValue: 0, loopToken: 0,
    audioCtx: null, audioSource: null, analyser: null, audioBuf: null,
    torch: false, zoom: 1, manual: {}, proTab: null, levelAngle: 0,
    reviewItems: [], urls: [], wakeLock: null, motionOk: false
  };

  const clamp = (v, a, b) => Math.min(Math.max(v, a), b);
  const even = (v) => Math.max(2, Math.floor(v) & ~1);
  const pct = (v) => (v * 100) + '%';

  // ---------------------------------------------------------------- Geometria dos recortes
  function fit(aspect, W, H) {
    if (W / H > aspect) return { w: even(H * aspect), h: even(H) };
    return { w: even(W), h: even(W / aspect) };
  }
  function cropV() {
    const W = state.srcW, H = state.srcH, s = fit(9 / 16, W, H);
    return { x: even((W - s.w) / 2), y: even((H - s.h) / 2), w: s.w, h: s.h };
  }
  function cropH(pan) {
    const W = state.srcW, H = state.srcH, s = fit(16 / 9, W, H);
    return { x: even((W - s.w) / 2), y: Math.floor((H - s.h) * clamp(pan, 0, 1)) & ~1, w: s.w, h: s.h };
  }
  function outSize(kind) {
    const map = { 720: [720, 1280], 1080: [1080, 1920], 2160: [2160, 3840] };
    const pair = map[settings.resolution] || map[1080];
    return kind === 'v' ? { w: pair[0], h: pair[1] } : { w: pair[1], h: pair[0] };
  }
  function bitrate(size) {
    const base = settings.quality === 'high' ? 16e6 : 10e6;
    return Math.round(Math.min(base * (size.w * size.h) / (1920 * 1080) * (settings.fps / 30), 60e6));
  }

  // ---------------------------------------------------------------- Formato de gravação
  const MIMES = ['video/mp4;codecs=avc1.640028,mp4a.40.2', 'video/mp4;codecs=avc1,mp4a.40.2', 'video/mp4;codecs=avc1', 'video/mp4', 'video/webm;codecs=vp9,opus', 'video/webm;codecs=vp8,opus', 'video/webm'];
  function pickMime() {
    if (!window.MediaRecorder) return '';
    for (const m of MIMES) {
      try { if (MediaRecorder.isTypeSupported(m)) return m; } catch (e) { /* ignora */ }
    }
    return '';
  }

  // ---------------------------------------------------------------- Banco local (IndexedDB)
  const DB = {
    _db: null,
    open() {
      if (this._db) return Promise.resolve(this._db);
      return new Promise((resolve, reject) => {
        const req = indexedDB.open('dualcam', 1);
        req.onupgradeneeded = () => {
          const db = req.result;
          if (!db.objectStoreNames.contains('items')) db.createObjectStore('items', { keyPath: 'id' });
        };
        req.onsuccess = () => { this._db = req.result; resolve(this._db); };
        req.onerror = () => reject(req.error);
      });
    },
    async run(mode, fn) {
      const db = await this.open();
      return new Promise((resolve, reject) => {
        const tx = db.transaction('items', mode);
        let out;
        const r = fn(tx.objectStore('items'));
        if (r && typeof r.then === 'function') r.then((v) => { out = v; });
        else out = r;
        tx.oncomplete = () => resolve(out);
        tx.onerror = () => reject(tx.error);
        tx.onabort = () => reject(tx.error);
      });
    },
    putAll(items) {
      return this.run('readwrite', (s) => {
        items.forEach((it) => {
          const clean = Object.assign({}, it);
          delete clean._url;
          s.put(clean);
        });
      });
    },
    all() {
      return this.run('readonly', (s) => new Promise((res) => {
        const req = s.getAll();
        req.onsuccess = () => res(req.result || []);
        req.onerror = () => res([]);
      }));
    },
    remove(ids) { return this.run('readwrite', (s) => { ids.forEach((id) => s.delete(id)); }); },
    clear() { return this.run('readwrite', (s) => { s.clear(); }); }
  };

  // ---------------------------------------------------------------- Câmera
  function stopStream() {
    if (state.stream) state.stream.getTracks().forEach((t) => t.stop());
    state.stream = null;
    state.track = null;
  }

  function waitForDimensions() {
    return new Promise((resolve) => {
      if (els.video.videoWidth) { resolve(); return; }
      const done = () => { els.video.removeEventListener('loadedmetadata', done); resolve(); };
      els.video.addEventListener('loadedmetadata', done);
      setTimeout(resolve, 3000);
    });
  }

  async function startCamera() {
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
      const err = new Error('Câmera indisponível'); err.name = 'NoMediaDevices'; throw err;
    }
    stopStream();
    const hi = settings.request4k;
    const video = {
      facingMode: { ideal: state.facing },
      width: { ideal: hi ? 3840 : 1920 },
      height: { ideal: hi ? 2160 : 1080 },
      frameRate: { ideal: Number(settings.fps) }
    };
    const audio = { echoCancellation: false, noiseSuppression: false, autoGainControl: true };
    let stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({ video, audio });
    } catch (e) {
      log(`getUserMedia (ideal) falhou: ${e.name} ${e.message}`);
      if (e.name === 'NotAllowedError') throw e;
      try {
        stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: state.facing }, audio: true });
      } catch (e2) {
        log(`getUserMedia simples falhou: ${e2.name} ${e2.message}`);
        stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: state.facing } });
        toast('Sem microfone: gravando sem som');
      }
    }
    state.stream = stream;
    state.track = stream.getVideoTracks()[0];
    state.track.addEventListener('ended', () => log('A câmera foi desligada pelo sistema'));
    els.video.srcObject = stream;
    applyMirror();
    try { await els.video.play(); } catch (e) { log('video.play: ' + e.message); }
    await waitForDimensions();

    const s = state.track.getSettings ? state.track.getSettings() : {};
    state.caps = state.track.getCapabilities ? state.track.getCapabilities() : {};
    log(`Câmera ${state.facing === 'user' ? 'frontal' : 'traseira'}: track ${s.width}x${s.height} @${s.frameRate || '?'}fps • quadro ${els.video.videoWidth}x${els.video.videoHeight}`);
    log('Capacidades do navegador: ' + (Object.keys(state.caps).join(', ') || 'nenhuma'));
    if (stream.getAudioTracks()[0]) log('Microfone: ' + (stream.getAudioTracks()[0].label || 'ok'));

    state.torch = false;
    state.manual = {};
    setupAudioMeter();
    buildZoom();
    buildShortcuts();
    updateTorchBtn();
    layout();
    startLoop();
  }

  function applyMirror() {
    const m = state.facing === 'user' && settings.mirrorFront;
    els.video.classList.toggle('mirror', m);
    els.zebra.classList.toggle('mirror', m);
  }

  // ---------------------------------------------------------------- Layout do visor
  function layout() {
    const W = els.video.videoWidth || 1080;
    const H = els.video.videoHeight || 1920;
    state.srcW = W;
    state.srcH = H;
    const vf = els.viewfinder;
    const vw = window.innerWidth;
    const maxH = window.innerHeight - vf.offsetTop;
    let w = vw, h = vw * H / W;
    if (h > maxH) { h = maxH; w = h * W / H; }
    vf.style.width = w + 'px';
    vf.style.height = h + 'px';
    vf.style.left = ((vw - w) / 2) + 'px';
    state.vfW = w;
    state.vfH = h;
    els.zebra.width = Math.max(1, Math.round(w));
    els.zebra.height = Math.max(1, Math.round(h));
    updateOverlay();
    updateInfoTexts();
  }

  function placeRect(el, r) {
    const W = state.srcW, H = state.srcH;
    el.style.left = pct(r.x / W);
    el.style.top = pct(r.y / H);
    el.style.width = pct(r.w / W);
    el.style.height = pct(r.h / H);
  }

  function updateOverlay() {
    const W = state.srcW, H = state.srcH;
    if (!W || !H) return;
    const mode = settings.mode;
    const showV = mode !== 'horizontal';
    const showH = mode !== 'vertical';
    const v = cropV();
    const hr = cropH(state.pan);

    placeRect(els.frameV, v);
    els.frameV.hidden = !showV;
    placeRect(els.band, hr);
    els.band.hidden = !showH;

    // Escurece tudo o que não entra em nenhum arquivo (área fora do 9:16 e fora do 16:9).
    const dc = els.dimCanvas;
    const cw = Math.max(1, Math.round(state.vfW)), ch = Math.max(1, Math.round(state.vfH));
    if (dc.width !== cw || dc.height !== ch) { dc.width = cw; dc.height = ch; }
    const dctx = dc.getContext('2d');
    const sx = cw / W, sy = ch / H;
    dctx.clearRect(0, 0, cw, ch);
    dctx.fillStyle = 'rgba(0,0,0,0.55)';
    dctx.fillRect(0, 0, cw, ch);
    if (showV) dctx.clearRect(v.x * sx, v.y * sy, v.w * sx, v.h * sy);
    if (showH) dctx.clearRect(hr.x * sx, hr.y * sy, hr.w * sx, hr.h * sy);

    const ov = outSize('v'), oh = outSize('h');
    els.chipV.textContent = `9:16 · ${ov.w}×${ov.h}`;
    els.chipH.textContent = `16:9 · ${oh.w}×${oh.h}`;

    els.grid.hidden = !settings.grid;
    els.level.hidden = !settings.level || !state.motionOk;
    els.histogram.hidden = !settings.histogram;
    els.viewfinder.classList.toggle('locked', state.bandLocked);
  }

  function updateInfoTexts() {
    const resLabel = { 720: '720p', 1080: '1080p', 2160: '4K' }[settings.resolution] || '1080p';
    els.fmtRes.textContent = resLabel;
    els.fmtFps.textContent = String(settings.fps);
    const mime = pickMime();
    els.fmtCodec.textContent = mime.indexOf('mp4') >= 0 ? 'MP4' : (mime ? 'WebM' : '—');
    if (state.srcW) {
      const v = cropV(), h = cropH(0.5), oh = outSize('h'), ov = outSize('v');
      els.srcInfo.textContent = `${state.srcW}×${state.srcH} • ${mime || 'sem gravador'}`;
      let note = `Pixels reais usados: 9:16 = ${v.w}×${v.h} • 16:9 = ${h.w}×${h.h}.`;
      if (h.w < oh.w * 0.9) note += ' O 16:9 será ampliado (fica menos nítido). Ative "Pedir 4K" ou use 720p.';
      if (v.h < ov.h * 0.9) note += ' O 9:16 também será ampliado.';
      els.resNote.textContent = note;
    }
  }

  // ---------------------------------------------------------------- Loop de quadros
  function startLoop() {
    const token = ++state.loopToken;
    const video = els.video;
    if ('requestVideoFrameCallback' in HTMLVideoElement.prototype) {
      const cb = (now) => {
        if (token !== state.loopToken) return;
        onFrame(now);
        video.requestVideoFrameCallback(cb);
      };
      video.requestVideoFrameCallback(cb);
    } else {
      const raf = (now) => {
        if (token !== state.loopToken) return;
        onFrame(now);
        requestAnimationFrame(raf);
      };
      requestAnimationFrame(raf);
    }
  }

  function onFrame(now) {
    const vw = els.video.videoWidth, vh = els.video.videoHeight;
    if (vw && vh && (vw !== state.srcW || vh !== state.srcH)) {
      log(`Quadro mudou para ${vw}x${vh}`);
      layout();
    }
    state.frameCount++;
    state.fpsCount++;
    if (!state.fpsTime) state.fpsTime = now;
    if (now - state.fpsTime >= 1000) {
      state.fpsValue = Math.round(state.fpsCount * 1000 / (now - state.fpsTime));
      state.fpsCount = 0;
      state.fpsTime = now;
      if (state.recording) updateFpsPill();
    }
    if (state.recording) drawOutputs();
    if ((settings.zebra || settings.histogram) && state.frameCount % 6 === 0) analyze();
    if (state.recording && state.frameCount % 2 === 0) updateMeter();
  }

  function drawOutputs() {
    const video = els.video;
    for (const o of state.outputs) {
      const r = o.kind === 'v' ? cropV() : cropH(state.pan);
      o.ctx.drawImage(video, r.x, r.y, r.w, r.h, 0, 0, o.canvas.width, o.canvas.height);
    }
  }

  // ---------------------------------------------------------------- Gravação
  const hiddenHolder = document.createElement('div');
  hiddenHolder.style.cssText = 'position:absolute;left:0;top:0;width:2px;height:2px;overflow:hidden;opacity:0.01;pointer-events:none;';
  els.app.appendChild(hiddenHolder);

  function stampOf(d) {
    const p = (n) => String(n).padStart(2, '0');
    return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}_${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`;
  }

  function makeThumb() {
    if (!state.srcW) return null;
    const r = cropV();
    const c = document.createElement('canvas');
    c.width = 96;
    c.height = Math.round(96 * r.h / r.w);
    try {
      c.getContext('2d').drawImage(els.video, r.x, r.y, r.w, r.h, 0, 0, c.width, c.height);
      return c.toDataURL('image/jpeg', 0.7);
    } catch (e) { return null; }
  }

  async function startRecording() {
    if (state.recording || !state.stream || !state.srcW) return;
    const mime = pickMime();
    if (!mime) { toast('Este navegador não grava vídeo'); return; }
    state.mime = mime;
    const kinds = settings.mode === 'vertical' ? ['v'] : settings.mode === 'horizontal' ? ['h'] : ['v', 'h'];
    const audioTrack = state.stream.getAudioTracks()[0];
    state.outputs = [];
    try {
      for (const k of kinds) {
        const size = outSize(k);
        const canvas = document.createElement('canvas');
        canvas.width = size.w;
        canvas.height = size.h;
        const ctx = canvas.getContext('2d', { alpha: false });
        ctx.imageSmoothingEnabled = true;
        ctx.imageSmoothingQuality = 'high';
        const r = k === 'v' ? cropV() : cropH(state.pan);
        ctx.drawImage(els.video, r.x, r.y, r.w, r.h, 0, 0, size.w, size.h);
        if (k === 'h' && kinds.length === 2) els.miniSlot.appendChild(canvas);
        else hiddenHolder.appendChild(canvas);
        const cs = canvas.captureStream(Number(settings.fps));
        if (audioTrack) cs.addTrack(audioTrack.clone());
        const rec = new MediaRecorder(cs, { mimeType: mime, videoBitsPerSecond: bitrate(size), audioBitsPerSecond: 128000 });
        const o = { kind: k, canvas, ctx, stream: cs, rec, chunks: [], size };
        rec.ondataavailable = (e) => { if (e.data && e.data.size) o.chunks.push(e.data); };
        rec.onerror = (e) => log(`Erro no gravador ${k}: ${(e.error && e.error.message) || 'desconhecido'}`);
        state.outputs.push(o);
      }
    } catch (e) {
      log('Falha ao preparar a gravação: ' + e.message);
      toast('Erro ao iniciar (veja os logs)');
      cleanupOutputs(state.outputs);
      state.outputs = [];
      return;
    }

    state.thumb = makeThumb();
    state.sessionId = Date.now();
    state.outputs.forEach((o) => o.rec.start(1000));
    state.recording = true;
    state.startTime = performance.now();
    state.fpsCount = 0;
    state.fpsTime = 0;
    log(`Gravando ${kinds.map((k) => (k === 'v' ? '9:16' : '16:9')).join(' + ')} • ${mime} • ${state.outputs.map((o) => o.size.w + 'x' + o.size.h).join(' / ')} • ${settings.fps}fps`);

    setRecordingUI(true);
    try { if (navigator.wakeLock) state.wakeLock = await navigator.wakeLock.request('screen'); } catch (e) { /* sem wake lock */ }
  }

  function cleanupOutputs(outs) {
    outs.forEach((o) => {
      try { o.stream.getTracks().forEach((t) => t.stop()); } catch (e) { /* ignora */ }
      if (o.canvas.parentNode) o.canvas.parentNode.removeChild(o.canvas);
    });
  }

  async function stopRecording() {
    if (!state.recording) return;
    state.recording = false;
    setRecordingUI(false);
    if (state.wakeLock) { try { await state.wakeLock.release(); } catch (e) { /* ignora */ } state.wakeLock = null; }

    const outs = state.outputs;
    state.outputs = [];
    await Promise.all(outs.map((o) => new Promise((resolve) => {
      o.rec.onstop = () => resolve();
      try { o.rec.stop(); } catch (e) { log('stop: ' + e.message); resolve(); }
    })));
    cleanupOutputs(outs);

    const type = state.mime.split(';')[0];
    const ext = type.indexOf('mp4') >= 0 ? 'mp4' : 'webm';
    const stamp = stampOf(new Date(state.sessionId));
    const seconds = Math.round((performance.now() - state.startTime) / 1000);
    const items = outs.map((o) => {
      const blob = new Blob(o.chunks, { type });
      return {
        id: `${state.sessionId}-${o.kind}`, session: state.sessionId, kind: 'video',
        format: o.kind === 'v' ? '9:16' : '16:9',
        name: `DualCam_${stamp}_${o.kind === 'v' ? 'vertical_9x16' : 'horizontal_16x9'}.${ext}`,
        mime: type, blob, thumb: state.thumb, createdAt: state.sessionId, size: blob.size, seconds
      };
    }).filter((it) => it.size > 0);

    items.forEach((it) => log(`${it.format}: ${(it.size / 1e6).toFixed(1)} MB • ${seconds}s`));
    if (!items.length) { toast('Nada foi gravado (veja os logs)'); return; }
    try { await DB.putAll(items); } catch (e) { log('Falha ao guardar no aparelho: ' + e.message); toast('Sem espaço para guardar no app'); }
    setGalleryThumb(state.thumb);
    showReview(items);
  }

  // ---------------------------------------------------------------- Foto dupla
  async function takePhoto(modeOverride) {
    if (!state.srcW) return;
    const mode = modeOverride || settings.mode;
    const kinds = mode === 'vertical' ? ['v'] : mode === 'horizontal' ? ['h'] : ['v', 'h'];
    flashScreen();
    const session = Date.now();
    const stamp = stampOf(new Date(session));
    const thumb = makeThumb();
    const items = [];
    for (const k of kinds) {
      const r = k === 'v' ? cropV() : cropH(state.pan);
      const c = document.createElement('canvas');
      c.width = r.w;
      c.height = r.h;
      c.getContext('2d').drawImage(els.video, r.x, r.y, r.w, r.h, 0, 0, r.w, r.h);
      const blob = await new Promise((res) => c.toBlob(res, 'image/jpeg', 0.92));
      if (blob) {
        items.push({
          id: `${session}-${k}`, session, kind: 'photo', format: k === 'v' ? '9:16' : '16:9',
          name: `DualCam_${stamp}_${k === 'v' ? 'vertical_9x16' : 'horizontal_16x9'}.jpg`,
          mime: 'image/jpeg', blob, thumb, createdAt: session, size: blob.size
        });
      }
    }
    log(`Foto: ${items.map((i) => i.format).join(' + ')} • ${state.srcW}x${state.srcH}`);
    if (!items.length) return;
    try { await DB.putAll(items); } catch (e) { log('Falha ao guardar foto: ' + e.message); }
    setGalleryThumb(thumb);
    if (state.recording) toast('Foto dupla guardada em Gravações');
    else showReview(items);
  }

  // ---------------------------------------------------------------- Salvar / compartilhar
  async function shareItems(items) {
    const files = items.map((it) => new File([it.blob], it.name, { type: it.mime }));
    if (navigator.canShare && navigator.canShare({ files })) {
      try {
        await navigator.share({ files });
        log('Compartilhado: ' + files.map((f) => f.name).join(', '));
        return true;
      } catch (e) {
        if (e.name !== 'AbortError') { log(`Compartilhar falhou: ${e.name} ${e.message}`); toast('Não deu para compartilhar'); }
        return false;
      }
    }
    for (const f of files) {
      const a = document.createElement('a');
      a.href = URL.createObjectURL(f);
      a.download = f.name;
      document.body.appendChild(a);
      a.click();
      setTimeout(() => { URL.revokeObjectURL(a.href); a.remove(); }, 5000);
    }
    toast('Arquivos baixados');
    return true;
  }

  function mediaFigure(it) {
    const fig = document.createElement('figure');
    const url = URL.createObjectURL(it.blob);
    state.urls.push(url);
    let m;
    if (it.kind === 'video') {
      m = document.createElement('video');
      m.src = url;
      m.muted = true;
      m.loop = true;
      m.autoplay = true;
      m.playsInline = true;
      m.setAttribute('playsinline', '');
      m.addEventListener('click', () => { m.muted = !m.muted; if (m.paused) m.play(); });
    } else {
      m = document.createElement('img');
      m.src = url;
      m.alt = 'Foto ' + it.format;
    }
    m.className = it.format === '9:16' ? 'v' : 'h';
    const cap = document.createElement('figcaption');
    cap.textContent = `${it.format} · ${(it.size / 1e6).toFixed(1)} MB`;
    const showDims = (w, h) => {
      if (!w || !h) return;
      const ok = it.format === '9:16' ? Math.abs(w / h - 9 / 16) < 0.02 : Math.abs(w / h - 16 / 9) < 0.05;
      cap.textContent = `${it.format} · ${w}×${h} · ${(it.size / 1e6).toFixed(1)} MB${ok ? '' : ' ⚠︎'}`;
      log(`Arquivo ${it.name}: ${w}x${h}`);
    };
    if (it.kind === 'video') m.addEventListener('loadedmetadata', () => showDims(m.videoWidth, m.videoHeight));
    else m.addEventListener('load', () => showDims(m.naturalWidth, m.naturalHeight));
    fig.appendChild(m);
    fig.appendChild(cap);
    return fig;
  }

  function revokeUrls() {
    state.urls.forEach((u) => URL.revokeObjectURL(u));
    state.urls = [];
  }

  function showReview(items) {
    state.reviewItems = items;
    revokeUrls();
    const photo = items[0].kind === 'photo';
    els.reviewTitle.textContent = items.length > 1 ? (photo ? '2 fotos prontas' : '2 vídeos prontos') : (photo ? 'Foto pronta' : 'Vídeo pronto');
    els.reviewItems.innerHTML = '';
    items.forEach((it) => els.reviewItems.appendChild(mediaFigure(it)));
    els.review.hidden = false;
    els.pro.hidden = true;
  }

  function closeReview() {
    els.review.hidden = true;
    els.reviewItems.innerHTML = '';
    revokeUrls();
  }

  // ---------------------------------------------------------------- Galeria
  function setGalleryThumb(dataUrl) {
    els.galleryBtn.style.backgroundImage = dataUrl ? `url("${dataUrl}")` : '';
  }

  async function openGallery() {
    closeReview();
    els.gallery.hidden = false;
    els.galleryList.innerHTML = '<p class="empty">Carregando…</p>';
    let items = [];
    try { items = await DB.all(); } catch (e) { log('Galeria: ' + e.message); }
    revokeUrls();
    els.galleryList.innerHTML = '';
    if (!items.length) { els.galleryList.innerHTML = '<p class="empty">Nenhuma gravação ainda.</p>'; return; }
    const sessions = new Map();
    items.sort((a, b) => b.createdAt - a.createdAt).forEach((it) => {
      if (!sessions.has(it.session)) sessions.set(it.session, []);
      sessions.get(it.session).push(it);
    });
    sessions.forEach((list) => {
      list.sort((a, b) => (a.format === '9:16' ? 0 : 1) - (b.format === '9:16' ? 0 : 1));
      const card = document.createElement('div');
      card.className = 'session';
      const d = new Date(list[0].createdAt);
      const total = list.reduce((s, it) => s + it.size, 0);
      const head = document.createElement('header');
      head.innerHTML = `<span>${d.toLocaleDateString('pt-BR')} ${d.toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' })}</span><span>${list[0].kind === 'photo' ? 'Foto' : 'Vídeo'} · ${(total / 1e6).toFixed(1)} MB</span>`;
      const row = document.createElement('div');
      row.className = 'items';
      list.forEach((it) => {
        const fig = mediaFigure(it);
        const media = fig.firstChild;
        if (it.kind === 'video') { media.autoplay = false; media.controls = true; media.preload = 'metadata'; }
        row.appendChild(fig);
      });
      const acts = document.createElement('div');
      acts.className = 'acts';
      const save = document.createElement('button');
      save.className = 'save';
      save.textContent = 'Salvar na galeria';
      save.addEventListener('click', () => shareItems(list));
      const del = document.createElement('button');
      del.textContent = 'Apagar';
      del.addEventListener('click', async () => {
        if (!window.confirm('Apagar esta gravação do app?')) return;
        await DB.remove(list.map((it) => it.id));
        card.remove();
        refreshGalleryThumb();
      });
      acts.appendChild(save);
      acts.appendChild(del);
      card.appendChild(head);
      card.appendChild(row);
      card.appendChild(acts);
      els.galleryList.appendChild(card);
    });
  }

  async function refreshGalleryThumb() {
    try {
      const items = await DB.all();
      items.sort((a, b) => b.createdAt - a.createdAt);
      setGalleryThumb(items[0] ? items[0].thumb : null);
    } catch (e) { /* ignora */ }
  }

  // ---------------------------------------------------------------- Interface de gravação
  let hintTimer = 0;
  function setRecordingUI(on) {
    els.app.classList.toggle('recording', on);
    els.topbar.hidden = on;
    els.recbar.hidden = !on;
    els.modes.hidden = on;
    els.idleBottom.hidden = on;
    els.recBottom.hidden = !on;
    els.shortcuts.hidden = on;
    els.pro.hidden = true;
    els.miniPreview.hidden = !(on && els.miniSlot.childElementCount > 0);
    clearInterval(state.timerId);
    clearTimeout(hintTimer);
    if (on) {
      els.timerText.textContent = '00:00';
      els.fpsText.textContent = `${settings.fps} fps`;
      els.fpsPill.className = 'pill glass ok';
      state.timerId = setInterval(() => {
        const s = Math.floor((performance.now() - state.startTime) / 1000);
        els.timerText.textContent = `${String(Math.floor(s / 60)).padStart(2, '0')}:${String(s % 60).padStart(2, '0')}`;
      }, 250);
      if (settings.mode !== 'vertical') {
        els.hint.hidden = false;
        hintTimer = setTimeout(() => { els.hint.hidden = true; }, 4500);
      }
    } else {
      els.hint.hidden = true;
      els.miniSlot.innerHTML = '';
      state.bandLocked = false;
      els.lockBtn.classList.remove('on');
      updateOverlay();
    }
  }

  function updateFpsPill() {
    els.fpsText.textContent = `${state.fpsValue} fps`;
    els.fpsPill.className = 'pill glass ' + (state.fpsValue >= settings.fps * 0.88 ? 'ok' : 'warn');
  }

  // ---------------------------------------------------------------- Medidor de áudio
  function setupAudioMeter() {
    const audioTrack = state.stream && state.stream.getAudioTracks()[0];
    if (!state.audioCtx || !audioTrack) return;
    try {
      if (state.audioSource) state.audioSource.disconnect();
      state.audioSource = state.audioCtx.createMediaStreamSource(new MediaStream([audioTrack]));
      state.analyser = state.audioCtx.createAnalyser();
      state.analyser.fftSize = 1024;
      state.audioBuf = new Float32Array(state.analyser.fftSize);
      state.audioSource.connect(state.analyser);
      if (state.audioCtx.state === 'suspended') state.audioCtx.resume();
    } catch (e) { log('Medidor de áudio: ' + e.message); }
  }

  const meterBars = Array.from(els.meter.children);
  const meterHeights = [8, 12, 16, 18, 14, 10];
  function updateMeter() {
    if (!state.analyser) return;
    state.analyser.getFloatTimeDomainData(state.audioBuf);
    let sum = 0;
    for (let i = 0; i < state.audioBuf.length; i += 2) sum += state.audioBuf[i] * state.audioBuf[i];
    const rms = Math.sqrt(sum / (state.audioBuf.length / 2));
    const db = 20 * Math.log10(rms + 1e-7);
    const level = clamp((db + 55) / 50, 0, 1);
    meterBars.forEach((b, i) => {
      const active = level > i / meterBars.length;
      b.style.height = (active ? meterHeights[i] : 4) + 'px';
      b.style.background = active ? (i >= 5 ? '#FF3B30' : i >= 4 ? '#FFD60A' : '#30D158') : 'rgba(255,255,255,.3)';
    });
  }

  // ---------------------------------------------------------------- Zebra e histograma
  const ana = document.createElement('canvas');
  const anaCtx = ana.getContext('2d', { willReadFrequently: true });
  const zebraCtx = els.zebra.getContext('2d');
  const histCtx = els.histCanvas.getContext('2d');
  let stripe = null;
  function stripePattern() {
    if (stripe) return stripe;
    const c = document.createElement('canvas');
    c.width = 8;
    c.height = 8;
    const x = c.getContext('2d');
    x.strokeStyle = 'rgba(255,255,255,0.8)';
    x.lineWidth = 2;
    x.beginPath();
    x.moveTo(-2, 10); x.lineTo(10, -2);
    x.moveTo(-2, 2); x.lineTo(2, -2);
    x.moveTo(6, 10); x.lineTo(10, 6);
    x.stroke();
    stripe = zebraCtx.createPattern(c, 'repeat');
    return stripe;
  }

  function analyze() {
    const W = state.srcW, H = state.srcH;
    if (!W) return;
    const aw = 72, ah = Math.max(1, Math.round(aw * H / W));
    if (ana.width !== aw || ana.height !== ah) { ana.width = aw; ana.height = ah; }
    let data;
    try {
      anaCtx.drawImage(els.video, 0, 0, aw, ah);
      data = anaCtx.getImageData(0, 0, aw, ah).data;
    } catch (e) { return; }
    const bins = new Float32Array(32);
    const zw = els.zebra.width, zh = els.zebra.height;
    const cw = zw / aw, ch = zh / ah;
    if (settings.zebra) {
      zebraCtx.clearRect(0, 0, zw, zh);
      zebraCtx.fillStyle = stripePattern();
    }
    for (let y = 0; y < ah; y++) {
      for (let x = 0; x < aw; x++) {
        const i = (y * aw + x) * 4;
        const l = 0.2126 * data[i] + 0.7152 * data[i + 1] + 0.0722 * data[i + 2];
        bins[Math.min(31, (l | 0) >> 3)]++;
        if (settings.zebra && l >= 242) zebraCtx.fillRect(x * cw, y * ch, cw + 0.6, ch + 0.6);
      }
    }
    if (settings.histogram) {
      const cwH = els.histCanvas.width, chH = els.histCanvas.height;
      let max = 1;
      for (let i = 0; i < 32; i++) max = Math.max(max, bins[i]);
      histCtx.clearRect(0, 0, cwH, chH);
      histCtx.fillStyle = 'rgba(255,255,255,0.78)';
      const bw = cwH / 32;
      for (let i = 0; i < 32; i++) {
        const bh = Math.max(1, (bins[i] / max) * chH);
        histCtx.fillRect(i * bw + 0.5, chH - bh, bw - 1, bh);
      }
    }
  }

  // ---------------------------------------------------------------- Nível (acelerômetro)
  function onMotion(e) {
    const g = e.accelerationIncludingGravity;
    if (!g || g.x == null || g.y == null) return;
    if (!state.motionOk) { state.motionOk = true; updateOverlay(); }
    let a = Math.atan2(g.x, g.y);
    if (a > Math.PI / 2) a -= Math.PI;
    else if (a < -Math.PI / 2) a += Math.PI;
    state.levelAngle = state.levelAngle * 0.75 + a * 0.25;
    const upright = Math.abs(g.z || 0) < 7.8;
    els.level.style.transform = `rotate(${state.levelAngle}rad)`;
    els.level.style.opacity = upright ? '1' : '0';
    els.level.classList.toggle('ok', Math.abs(state.levelAngle) < 0.012);
  }

  // ---------------------------------------------------------------- Zoom e lanterna
  function buildZoom() {
    els.zoom.innerHTML = '';
    const z = state.caps.zoom;
    if (!z || !(z.max > z.min)) { els.zoom.hidden = true; return; }
    const opts = [0.5, 1, 2, 3, 5].filter((v) => v >= z.min - 0.001 && v <= z.max + 0.001).slice(0, 4);
    if (opts.length < 2) { els.zoom.hidden = true; return; }
    const cur = (state.track.getSettings().zoom) || 1;
    state.zoom = opts.reduce((best, v) => (Math.abs(v - cur) < Math.abs(best - cur) ? v : best), opts[0]);
    opts.forEach((v) => {
      const b = document.createElement('button');
      b.dataset.z = String(v);
      b.addEventListener('click', () => setZoom(v));
      els.zoom.appendChild(b);
    });
    els.zoom.hidden = false;
    markZoom();
  }
  function markZoom() {
    Array.from(els.zoom.children).forEach((b) => {
      const v = Number(b.dataset.z);
      const on = v === state.zoom;
      b.classList.toggle('on', on);
      const base = v === 0.5 ? '.5' : String(v);
      b.textContent = on ? base + '×' : base;
    });
  }
  async function setZoom(v) {
    try {
      await state.track.applyConstraints({ advanced: [{ zoom: v }] });
      state.zoom = v;
      markZoom();
    } catch (e) { log('Zoom: ' + e.message); }
  }

  function updateTorchBtn() {
    els.torchBtn.style.opacity = state.caps.torch ? '1' : '0.4';
    els.torchBtn.classList.toggle('on', state.torch);
  }
  async function toggleTorch() {
    if (!state.caps.torch) { toast('O navegador não libera a lanterna aqui'); return; }
    const on = !state.torch;
    try {
      await state.track.applyConstraints({ advanced: [{ torch: on }] });
      state.torch = on;
    } catch (e) { log('Lanterna: ' + e.message); }
    updateTorchBtn();
  }

  // ---------------------------------------------------------------- Controles Pro
  const PRO_DEFS = [
    { key: 'ev', label: 'EV', cap: 'exposureCompensation', unit: 'EV', log: false,
      fmt: (v) => (v >= 0 ? '+' : '') + v.toFixed(1),
      set: (v) => ({ exposureMode: 'continuous', exposureCompensation: v }), auto: () => ({ exposureCompensation: 0 }) },
    { key: 'iso', label: 'ISO', cap: 'iso', unit: 'ISO', log: true,
      fmt: (v) => String(Math.round(v)),
      set: (v) => ({ exposureMode: 'manual', iso: v }), auto: () => ({ exposureMode: 'continuous' }) },
    { key: 'shutter', label: 'Obtur.', cap: 'exposureTime', unit: 's', log: true,
      fmt: (v) => { const s = v / 10000; return s >= 1 ? s.toFixed(1) : '1/' + Math.round(1 / s); },
      set: (v) => ({ exposureMode: 'manual', exposureTime: v }), auto: () => ({ exposureMode: 'continuous' }) },
    { key: 'wb', label: 'WB', cap: 'colorTemperature', unit: 'K', log: false,
      fmt: (v) => String(Math.round(v)),
      set: (v) => ({ whiteBalanceMode: 'manual', colorTemperature: v }), auto: () => ({ whiteBalanceMode: 'continuous' }) },
    { key: 'focus', label: 'Foco', cap: 'focusDistance', unit: 'm', log: false,
      fmt: (v) => v.toFixed(2),
      set: (v) => ({ focusMode: 'manual', focusDistance: v }), auto: () => ({ focusMode: 'continuous' }) }
  ];

  function availableDefs() {
    return PRO_DEFS.filter((d) => {
      const c = state.caps[d.cap];
      return c && typeof c.min === 'number' && c.max > c.min;
    });
  }

  function manualFor(d) {
    if (!state.manual[d.key]) {
      const c = state.caps[d.cap];
      const cur = state.track && state.track.getSettings ? state.track.getSettings()[d.cap] : undefined;
      const value = typeof cur === 'number' ? cur : (d.key === 'ev' ? 0 : (c.min + c.max) / 2);
      state.manual[d.key] = { value, auto: true };
    }
    return state.manual[d.key];
  }

  function toT(d, v) {
    const c = state.caps[d.cap];
    if (d.log && c.min > 0) return Math.log(v / c.min) / Math.log(c.max / c.min);
    return (v - c.min) / (c.max - c.min);
  }
  function fromT(d, t) {
    const c = state.caps[d.cap];
    let v = (d.log && c.min > 0) ? c.min * Math.pow(c.max / c.min, t) : c.min + t * (c.max - c.min);
    if (c.step) v = Math.round(v / c.step) * c.step;
    return clamp(v, c.min, c.max);
  }

  let applyBusy = false, applyNext = null;
  async function applyAdvanced(c) {
    if (!state.track) return;
    if (applyBusy) { applyNext = c; return; }
    applyBusy = true;
    try { await state.track.applyConstraints({ advanced: [c] }); }
    catch (e) { log('Ajuste recusado ' + JSON.stringify(c) + ': ' + e.message); }
    applyBusy = false;
    if (applyNext) { const n = applyNext; applyNext = null; applyAdvanced(n); }
  }

  function buildShortcuts() {
    els.tileEV.hidden = !state.caps.exposureCompensation;
    els.tileWB.hidden = !state.caps.colorTemperature;
    updateShortcutValues();
  }
  function updateShortcutValues() {
    const ev = state.manual.ev;
    els.tileEVv.textContent = ev ? (ev.value >= 0 ? '+' : '') + ev.value.toFixed(1) : '+0.0';
    const wb = state.manual.wb;
    els.tileWBv.textContent = wb && !wb.auto ? String(Math.round(wb.value)) : 'Auto';
  }

  function openPro(tabKey) {
    const defs = availableDefs();
    els.proTabs.innerHTML = '';
    if (!defs.length) {
      els.proTabs.hidden = true;
      els.proManual.hidden = true;
      els.proNote.hidden = false;
    } else {
      els.proTabs.hidden = false;
      els.proManual.hidden = false;
      els.proNote.hidden = true;
      if (!defs.some((d) => d.key === state.proTab)) state.proTab = defs[0].key;
      if (tabKey && defs.some((d) => d.key === tabKey)) state.proTab = tabKey;
      defs.forEach((d) => {
        const b = document.createElement('button');
        b.textContent = d.label;
        b.setAttribute('role', 'tab');
        b.dataset.key = d.key;
        b.addEventListener('click', () => { state.proTab = d.key; renderProTab(); });
        els.proTabs.appendChild(b);
      });
      renderProTab();
    }
    refreshToggles();
    els.pro.hidden = false;
  }

  function currentDef() { return PRO_DEFS.find((d) => d.key === state.proTab); }

  function renderProTab() {
    const d = currentDef();
    if (!d) return;
    Array.from(els.proTabs.children).forEach((b) => b.classList.toggle('on', b.dataset.key === d.key));
    const m = manualFor(d);
    const c = state.caps[d.cap];
    els.proValue.textContent = d.fmt(m.value);
    els.proUnit.textContent = d.unit;
    els.proAuto.classList.toggle('on', m.auto);
    const ticks = els.ruler.querySelector('.ticks');
    const labels = els.ruler.querySelector('.rlabels');
    if (!ticks.childElementCount) {
      for (let i = 0; i <= 16; i++) {
        const t = document.createElement('i');
        if (i % 4 === 0) t.className = 'major';
        ticks.appendChild(t);
      }
    }
    labels.innerHTML = '';
    [0, 0.25, 0.5, 0.75, 1].forEach((t) => {
      const s = document.createElement('span');
      s.textContent = d.fmt(fromT(d, t));
      labels.appendChild(s);
    });
    els.ruler.querySelector('.needle').style.left = pct(clamp(toT(d, m.value), 0, 1));
    void c;
  }

  function onRuler(e) {
    const d = currentDef();
    if (!d) return;
    const rect = els.ruler.getBoundingClientRect();
    const t = clamp((e.clientX - rect.left) / rect.width, 0, 1);
    const m = manualFor(d);
    m.value = fromT(d, t);
    m.auto = false;
    renderProTab();
    updateShortcutValues();
    applyAdvanced(d.set(m.value));
  }

  function refreshToggles() {
    els.pro.querySelectorAll('.tgl').forEach((b) => {
      const k = b.dataset.toggle;
      const on = !!settings[k];
      b.classList.toggle('on', on);
      b.querySelector('small').textContent = on ? (k === 'zebra' ? '95%' : 'ligado') : 'desligado';
    });
  }

  // ---------------------------------------------------------------- Foco por toque e arraste da faixa
  let drag = null;
  function canPan() { return !state.bandLocked && settings.mode !== 'vertical'; }
  function setPanFromY(yN) {
    if (!state.srcH) return;
    const hN = cropH(0.5).h / state.srcH;
    if (hN >= 0.999) { state.pan = 0.5; return; }
    state.pan = clamp((yN - hN / 2) / (1 - hN), 0, 1);
    updateOverlay();
  }
  function focusAt(clientX, clientY) {
    const rect = els.viewfinder.getBoundingClientRect();
    const x = (clientX - rect.left) / rect.width;
    const y = (clientY - rect.top) / rect.height;
    const mk = els.focusMarker;
    mk.style.left = pct(x);
    mk.style.top = pct(y);
    mk.classList.remove('show');
    void mk.offsetWidth;
    mk.classList.add('show');
    clearTimeout(focusAt.t);
    focusAt.t = setTimeout(() => mk.classList.remove('show'), 1200);
    const px = (state.facing === 'user' && settings.mirrorFront) ? 1 - x : x;
    if (state.track && state.caps.focusMode) applyAdvanced({ pointsOfInterest: [{ x: px, y }] });
  }
  els.viewfinder.addEventListener('pointerdown', (e) => {
    drag = { id: e.pointerId, x: e.clientX, y: e.clientY, moved: false };
    try { els.viewfinder.setPointerCapture(e.pointerId); } catch (err) { /* ignora */ }
  });
  els.viewfinder.addEventListener('pointermove', (e) => {
    if (!drag || e.pointerId !== drag.id) return;
    if (!drag.moved && Math.hypot(e.clientX - drag.x, e.clientY - drag.y) > 8) drag.moved = true;
    if (drag.moved && canPan()) {
      const rect = els.viewfinder.getBoundingClientRect();
      setPanFromY((e.clientY - rect.top) / rect.height);
    }
  });
  els.viewfinder.addEventListener('pointerup', (e) => {
    if (!drag || e.pointerId !== drag.id) return;
    if (!drag.moved) {
      if (!els.pro.hidden) els.pro.hidden = true;
      else focusAt(e.clientX, e.clientY);
    }
    drag = null;
  });
  els.viewfinder.addEventListener('pointercancel', () => { drag = null; });

  // ---------------------------------------------------------------- Toast e flash
  let toastTimer = 0;
  function toast(text) {
    els.toast.textContent = text;
    els.toast.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { els.toast.hidden = true; }, 2600);
  }
  function flashScreen() {
    els.flash.classList.add('on');
    requestAnimationFrame(() => requestAnimationFrame(() => els.flash.classList.remove('on')));
  }

  // ---------------------------------------------------------------- Modos
  function setMode(mode) {
    settings.mode = mode;
    saveSettings();
    Array.from(els.modes.children).forEach((b) => b.classList.toggle('on', b.dataset.mode === mode));
    els.recordBtn.classList.toggle('photo', mode === 'photo');
    els.recordBtn.setAttribute('aria-label', mode === 'photo' ? 'Tirar foto' : 'Gravar');
    updateOverlay();
  }

  // ---------------------------------------------------------------- Página de ajustes
  function refreshSettingsUI() {
    els.settings.querySelectorAll('.seg').forEach((seg) => {
      const key = seg.dataset.key;
      Array.from(seg.children).forEach((b) => b.classList.toggle('on', String(settings[key]) === b.dataset.v));
    });
    els.settings.querySelectorAll('.switchRow').forEach((row) => {
      const on = !!settings[row.dataset.switch];
      row.classList.toggle('on', on);
      row.setAttribute('role', 'switch');
      row.setAttribute('aria-checked', String(on));
    });
    updateInfoTexts();
  }

  async function onSettingChanged(key) {
    saveSettings();
    refreshSettingsUI();
    if (key === 'bandStart') state.pan = Number(settings.bandStart);
    if (key === 'mirrorFront') applyMirror();
    if ((key === 'fps' || key === 'request4k') && !state.recording && state.stream) {
      try { await startCamera(); } catch (e) { log('Reiniciar câmera: ' + e.message); toast('Não deu para reiniciar a câmera'); }
    }
    updateOverlay();
    updateInfoTexts();
  }

  els.settings.querySelectorAll('.seg').forEach((seg) => {
    seg.addEventListener('click', (e) => {
      const b = e.target.closest('button');
      if (!b) return;
      const key = seg.dataset.key;
      const raw = b.dataset.v;
      settings[key] = isNaN(Number(raw)) ? raw : Number(raw);
      onSettingChanged(key);
    });
  });
  els.settings.querySelectorAll('.switchRow').forEach((row) => {
    row.addEventListener('click', () => {
      const key = row.dataset.switch;
      settings[key] = !settings[key];
      onSettingChanged(key);
    });
  });

  // ---------------------------------------------------------------- Botões
  els.recordBtn.addEventListener('click', () => {
    if (settings.mode === 'photo') takePhoto('dual');
    else startRecording();
  });
  els.stopBtn.addEventListener('click', stopRecording);
  els.snapBtn.addEventListener('click', () => takePhoto(settings.mode === 'photo' ? 'dual' : settings.mode));
  els.lockBtn.addEventListener('click', () => {
    state.bandLocked = !state.bandLocked;
    els.lockBtn.classList.toggle('on', state.bandLocked);
    updateOverlay();
    toast(state.bandLocked ? 'Faixa 16:9 travada' : 'Faixa 16:9 livre');
  });
  els.flipBtn.addEventListener('click', async () => {
    if (state.recording) return;
    state.facing = state.facing === 'environment' ? 'user' : 'environment';
    try { await startCamera(); } catch (e) { log('Trocar câmera: ' + e.message); toast('Não deu para trocar de câmera'); }
  });
  els.torchBtn.addEventListener('click', toggleTorch);
  els.settingsBtn.addEventListener('click', () => { refreshSettingsUI(); els.settings.hidden = false; });
  els.formatPill.addEventListener('click', () => { refreshSettingsUI(); els.settings.hidden = false; });
  els.galleryBtn.addEventListener('click', openGallery);
  els.modes.addEventListener('click', (e) => {
    const b = e.target.closest('button');
    if (b && !state.recording) setMode(b.dataset.mode);
  });
  els.tilePro.addEventListener('click', () => openPro());
  els.tileEV.addEventListener('click', () => openPro('ev'));
  els.tileWB.addEventListener('click', () => openPro('wb'));
  els.proClose.addEventListener('click', () => { els.pro.hidden = true; });
  els.proAuto.addEventListener('click', () => {
    const d = currentDef();
    if (!d) return;
    const m = manualFor(d);
    m.auto = true;
    if (d.key === 'ev') m.value = 0;
    renderProTab();
    updateShortcutValues();
    applyAdvanced(d.auto());
  });
  els.ruler.addEventListener('pointerdown', (e) => {
    try { els.ruler.setPointerCapture(e.pointerId); } catch (err) { /* ignora */ }
    onRuler(e);
  });
  els.ruler.addEventListener('pointermove', (e) => { if (e.buttons || e.pressure > 0) onRuler(e); });
  els.pro.querySelectorAll('.tgl').forEach((b) => {
    b.addEventListener('click', () => {
      const k = b.dataset.toggle;
      settings[k] = !settings[k];
      saveSettings();
      if (k === 'zebra' && !settings.zebra) zebraCtx.clearRect(0, 0, els.zebra.width, els.zebra.height);
      refreshToggles();
      updateOverlay();
    });
  });
  els.reviewSave.addEventListener('click', () => shareItems(state.reviewItems));
  els.reviewClose.addEventListener('click', closeReview);
  els.reviewGallery.addEventListener('click', openGallery);
  document.querySelectorAll('[data-close]').forEach((b) => {
    b.addEventListener('click', () => {
      const id = b.dataset.close;
      els[id].hidden = true;
      if (id === 'gallery') { els.galleryList.innerHTML = ''; revokeUrls(); }
    });
  });
  els.openLogs.addEventListener('click', () => { els.logText.textContent = logLines.join('\n'); els.logs.hidden = false; });
  els.copyLogs.addEventListener('click', async () => {
    try { await navigator.clipboard.writeText(logLines.join('\n')); toast('Logs copiados'); }
    catch (e) { toast('Não deu para copiar'); }
  });
  els.clearAll.addEventListener('click', async () => {
    if (!window.confirm('Apagar todas as gravações guardadas no app?')) return;
    await DB.clear();
    revokeUrls();
    els.galleryList.innerHTML = '<p class="empty">Nenhuma gravação ainda.</p>';
    setGalleryThumb(null);
  });

  // ---------------------------------------------------------------- Início
  function startErrorText(e) {
    if (e.name === 'NotAllowedError') return 'Permissão da câmera negada. Libere em Ajustes > Apps > Safari > Câmera (ou no “aA” da barra de endereço) e tente de novo.';
    if (e.name === 'NotFoundError') return 'Nenhuma câmera encontrada.';
    if (e.name === 'NoMediaDevices') return 'A câmera só funciona pelo endereço https no Safari.';
    if (e.name === 'NotReadableError') return 'A câmera está em uso por outro app. Feche-o e tente de novo.';
    return `Não deu para abrir a câmera (${e.name}).`;
  }

  els.startBtn.addEventListener('click', async () => {
    try { state.audioCtx = new (window.AudioContext || window.webkitAudioContext)(); } catch (e) { state.audioCtx = null; }
    let motionPromise = null;
    if (typeof DeviceMotionEvent !== 'undefined' && typeof DeviceMotionEvent.requestPermission === 'function') {
      motionPromise = DeviceMotionEvent.requestPermission().catch(() => 'denied');
    }
    els.startBtn.disabled = true;
    els.startBtn.textContent = 'Abrindo…';
    els.startError.hidden = true;
    try {
      await startCamera();
      els.start.hidden = true;
    } catch (e) {
      log(`Câmera: ${e.name} ${e.message}`);
      els.startError.textContent = startErrorText(e);
      els.startError.hidden = false;
      els.startBtn.disabled = false;
      els.startBtn.textContent = 'Tentar de novo';
      return;
    }
    const motion = motionPromise ? await motionPromise : 'granted';
    if (motion === 'granted') window.addEventListener('devicemotion', onMotion);
    else log('Sem acesso ao acelerômetro (nível desativado)');
    if (navigator.storage && navigator.storage.persist) navigator.storage.persist().catch(() => {});
  });

  // ---------------------------------------------------------------- Ciclo de vida
  window.addEventListener('resize', () => { if (state.stream) layout(); });
  document.addEventListener('visibilitychange', async () => {
    if (document.hidden) {
      if (state.recording) { log('App foi para segundo plano: encerrando a gravação'); stopRecording(); }
    } else if (state.stream && (!state.track || state.track.readyState === 'ended')) {
      log('Voltou ao app: reabrindo a câmera');
      try { await startCamera(); } catch (e) { log('Reabrir câmera: ' + e.message); }
    }
  });

  const rotateMsg = document.createElement('div');
  rotateMsg.id = 'rotateMsg';
  rotateMsg.textContent = 'Use o celular em pé';
  els.app.appendChild(rotateMsg);

  const standalone = window.navigator.standalone === true || window.matchMedia('(display-mode: standalone)').matches;
  const isIOS = /iPhone|iPad|iPod/.test(navigator.userAgent);
  els.installTip.hidden = !(isIOS && !standalone);

  setMode(settings.mode);
  refreshSettingsUI();
  refreshGalleryThumb();
  log(`DualCam web 0.2.2 • ${navigator.userAgent}`);
  log(`Gravador: ${pickMime() || 'indisponível'} • instalado: ${standalone}`);

  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.register('sw.js').catch((e) => log('Service worker: ' + e.message));
  }
})();
