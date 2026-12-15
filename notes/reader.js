/* CySec P1 — Synced Lecture Audiobook Player (with Web Speech API fallback) */
(() => {
  'use strict';

  const PREFS_KEY = 'cysec_audio_prefs_v1';
  const POS_PREFIX = 'cysec_audio_pos_';
  const LAST_KEY = 'cysec_audio_last_v1';
  const AUTOPLAY_KEY = 'cysec_audio_autoplay_v1';

  const SPEEDS = [0.85, 1, 1.15, 1.25, 1.5, 1.75, 2];

  const DEFAULT_PREFS = {
    speed: 1,
    includeCode: true,    // brief spoken cues for code blocks & diagrams
    includeTables: true,
    includeQuiz: true,
    quizPause: true,      // 4s think pause + auto-open <details>
    autoScroll: true,
    autoNext: false,
  };

  function loadPrefs() {
    try {
      return { ...DEFAULT_PREFS, ...JSON.parse(localStorage.getItem(PREFS_KEY) || '{}') };
    } catch {
      return { ...DEFAULT_PREFS };
    }
  }

  function savePrefs(p) {
    try { localStorage.setItem(PREFS_KEY, JSON.stringify(p)); } catch {}
  }

  function fmtTime(sec) {
    if (!Number.isFinite(sec) || sec < 0) sec = 0;
    const s = Math.floor(sec);
    const m = Math.floor(s / 60);
    const r = s % 60;
    return `${m}:${r < 10 ? '0' : ''}${r}`;
  }

  function fmtMins(sec) {
    const m = Math.max(1, Math.round((sec || 0) / 60));
    return `${m} min`;
  }

  function fmtHoursMins(sec) {
    const totalMin = Math.round((sec || 0) / 60);
    const h = Math.floor(totalMin / 60);
    const m = totalMin % 60;
    return h > 0 ? `${h}h ${m}m` : `${m}m`;
  }

  function getSavedPos(slug) {
    try {
      const raw = localStorage.getItem(POS_PREFIX + slug);
      return raw ? JSON.parse(raw) : null;
    } catch {
      return null;
    }
  }

  function savePos(slug, data) {
    try {
      localStorage.setItem(POS_PREFIX + slug, JSON.stringify(data));
      localStorage.setItem(LAST_KEY, slug);
    } catch {}
  }

  // -------------------------------------------------------------------------
  // Index page mode: duration badges + "Continue listening" banner
  // -------------------------------------------------------------------------
  if (window.__LECTURE_PLAYLIST__ && !window.__LECTURE_AUDIO__) {
    const playlist = window.__LECTURE_PLAYLIST__;
    const byHref = new Map(playlist.map((item) => [item.href, item]));
    let totalSec = 0;

    document.querySelectorAll('a.card[href]').forEach((card) => {
      const item = byHref.get(card.getAttribute('href'));
      if (!item) return;
      totalSec += item.duration || 0;
      const numEl = card.querySelector('.n');
      if (numEl) {
        const badge = document.createElement('span');
        badge.className = 'audio-pill';
        const saved = getSavedPos(item.slug);
        const pct = saved && item.duration > 0 ? Math.min(100, Math.round((saved.time / item.duration) * 100)) : 0;
        badge.textContent = pct >= 95 ? `✓ ${fmtMins(item.duration)}` : pct > 3 ? `🎧 ${fmtMins(item.duration)} · ${pct}%` : `🎧 ${fmtMins(item.duration)}`;
        if (pct >= 95) badge.classList.add('done');
        numEl.appendChild(badge);
      }
    });

    const tldr = document.querySelector('.tldr');
    if (tldr && playlist.length > 0) {
      const bar = document.createElement('div');
      bar.className = 'audio-index-banner';

      const lastSlug = (() => { try { return localStorage.getItem(LAST_KEY); } catch { return null; } })();
      const lastItem = playlist.find((x) => x.slug === lastSlug) || playlist[0];
      const lastSaved = lastItem ? getSavedPos(lastItem.slug) : null;
      const isResume = lastSaved && lastSaved.time > 5 && lastSaved.time < (lastItem.duration - 5);

      bar.innerHTML = `
        <div class="aib-left">
          <span class="aib-icon" aria-hidden="true">🎧</span>
          <div>
            <strong>Audio lectures ready</strong>
            <div class="aib-sub">${playlist.length} lectures · ${fmtHoursMins(totalSec)} total · Synced text highlighting, chapter jumps &amp; quiz pauses</div>
          </div>
        </div>
        <a class="aib-btn" href="${lastItem.href}#listen">${isResume ? `▶ Resume: ${lastItem.title} (${fmtTime(lastSaved.time)})` : `▶ Start Lecture 01`}</a>
      `;
      tldr.insertAdjacentElement('afterend', bar);
    }
    return;
  }

  // -------------------------------------------------------------------------
  // Lecture page mode
  // -------------------------------------------------------------------------
  const meta = window.__LECTURE_AUDIO__;
  const main = document.querySelector('main');
  if (!main) return;

  const prefs = loadPrefs();
  const slug = meta ? meta.slug : (location.pathname.split('/').pop() || 'lecture').replace(/\.html$/i, '');
  const segments = meta && Array.isArray(meta.segments) ? meta.segments : [];
  const chapters = meta && Array.isArray(meta.chapters) ? meta.chapters : [];

  // Map segment ID -> DOM elements
  const segEls = new Map();
  document.querySelectorAll('[data-seg]').forEach((el) => {
    const id = Number(el.getAttribute('data-seg'));
    if (!segEls.has(id)) segEls.set(id, []);
    segEls.get(id).push(el);
  });

  function isSegmentEnabled(seg) {
    if (!seg) return false;
    if ((seg.kind === 'code' || seg.kind === 'figure') && !prefs.includeCode) return false;
    if (seg.kind === 'table' && !prefs.includeTables) return false;
    if ((seg.kind === 'quiz-q' || seg.kind === 'quiz-a') && !prefs.includeQuiz) return false;
    return true;
  }

  function findSegmentAtTime(t) {
    if (!segments.length) return -1;
    let lo = 0;
    let hi = segments.length - 1;
    let best = 0;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (segments[mid].start <= t + 0.04) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return best;
  }

  function findNextEnabledIndex(fromIdx) {
    for (let i = Math.max(0, fromIdx); i < segments.length; i++) {
      if (isSegmentEnabled(segments[i])) return i;
    }
    return -1;
  }

  function getNextLectureHref() {
    const links = document.querySelectorAll('.pager a[href]');
    for (const a of links) {
      if (a.textContent && /Next/i.test(a.textContent)) {
        const href = a.getAttribute('href');
        if (href && href !== 'index.html') return href;
      }
    }
    return null;
  }

  // Audio element (primary neural MP3 mode)
  const audio = new Audio();
  audio.preload = 'metadata';
  if (meta && meta.audio) {
    audio.src = meta.audio;
  }
  audio.playbackRate = prefs.speed;

  // State
  let usingFallbackTTS = !meta || !meta.audio;
  let isPlaying = false;
  let activeSegIdx = -1;
  let userScrolledUntil = 0;
  let barVisible = false;
  let modeMenuOpen = false;
  let quizTimer = null;
  let quizCountdown = 0;
  let quizPendingAnswerIdx = -1;
  let pausedQuizSegId = -1;
  let explicitOverrideSegId = -1;
  let rafId = null;
  let lastSavedAt = 0;

  // Fallback Web Speech state (if MP3 missing)
  let wsQueueIdx = 0;

  // -------------------------------------------------------------------------
  // Build UI: Topbar button, Hero card, Sticky Player Bar, Quiz Toast
  // -------------------------------------------------------------------------
  const topbar = document.querySelector('.topbar');
  let topBtn = null;
  if (topbar) {
    topBtn = document.createElement('button');
    topBtn.type = 'button';
    topBtn.className = 'audio-top-btn';
    topBtn.innerHTML = `<span class="atb-ico">▶</span> <span class="atb-lbl">Listen${meta ? ` · ${fmtMins(meta.duration)}` : ''}</span>`;
    topBtn.title = 'Play / pause lecture audio (Space)';
    const navLink = topbar.querySelector('a.nav');
    if (navLink) topbar.insertBefore(topBtn, navLink);
    else topbar.appendChild(topBtn);
  }

  // Hero strip right after lecture-head
  const headEl = main.querySelector('header.lecture-head');
  const savedInit = getSavedPos(slug);
  const canResume = savedInit && meta && savedInit.time > 4 && savedInit.time < (meta.duration - 5);
  let heroBtn = null;
  let heroStatus = null;
  if (headEl) {
    const hero = document.createElement('div');
    hero.className = 'audio-hero';
    hero.innerHTML = `
      <button type="button" class="ah-play">
        <span class="ah-ico">▶</span>
        <span class="ah-txt">${canResume ? `Resume lecture (${fmtTime(savedInit.time)})` : 'Listen to this lecture'}</span>
      </button>
      <div class="ah-meta">
        <span class="ah-dur">${meta ? `${fmtTime(meta.duration)} · ${chapters.length} sections` : 'Browser reader'}</span>
        <span class="ah-hint">Hover any paragraph and click ▶ (or Alt+click) to jump there</span>
      </div>
      ${meta ? `<a class="ah-dl" href="${meta.audio}" download="${slug}.mp3" title="Download MP3 for offline listening">⬇ MP3</a>` : ''}
    `;
    headEl.insertAdjacentElement('afterend', hero);
    heroBtn = hero.querySelector('.ah-play');
    heroStatus = hero.querySelector('.ah-txt');
  }

  // Sticky bottom player bar
  const bar = document.createElement('div');
  bar.className = 'audio-bar hidden';
  bar.setAttribute('role', 'region');
  bar.setAttribute('aria-label', 'Lecture audio player');
  bar.innerHTML = `
    <div class="ab-quiz-toast hidden" role="status">
      <span class="aqt-msg">Think of your answer… revealing in <strong class="aqt-sec">4</strong>s</span>
      <button type="button" class="aqt-btn aqt-reveal">Reveal now</button>
      <button type="button" class="aqt-btn aqt-stay">Stay paused</button>
    </div>
    <div class="ab-progress-wrap" title="Click or drag to seek">
      <div class="ab-progress-track">
        <div class="ab-progress-fill"></div>
        <div class="ab-chapters"></div>
        <div class="ab-progress-thumb"></div>
      </div>
      <div class="ab-tooltip hidden"></div>
    </div>
    <div class="ab-row">
      <div class="ab-controls">
        <button type="button" class="ab-btn" data-act="prev-sec" title="Previous section ([)">⏮</button>
        <button type="button" class="ab-btn ab-skip" data-act="back-10" title="Back 10s (←)">↺10</button>
        <button type="button" class="ab-btn ab-play" data-act="toggle" title="Play / Pause (Space)">▶</button>
        <button type="button" class="ab-btn ab-skip" data-act="fwd-10" title="Forward 10s (→)">10↻</button>
        <button type="button" class="ab-btn" data-act="next-sec" title="Next section (])">⏭</button>
      </div>
      <div class="ab-info">
        <span class="ab-time"><span class="ab-cur">0:00</span> / <span class="ab-tot">${meta ? fmtTime(meta.duration) : '--:--'}</span></span>
        <span class="ab-sec-name">${chapters[0] ? chapters[0].title : (meta ? meta.title : '')}</span>
      </div>
      <div class="ab-right">
        <button type="button" class="ab-pill ab-speed" data-act="speed" title="Playback speed">${prefs.speed}×</button>
        <div class="ab-mode-wrap">
          <button type="button" class="ab-pill ab-mode-btn" data-act="mode" title="Lecture reading options">⚙ Mode</button>
          <div class="ab-popover hidden">
            <div class="ab-pop-title">Lecture mode</div>
            <label><input type="checkbox" data-pref="includeCode"> Announce code &amp; diagrams</label>
            <label><input type="checkbox" data-pref="includeTables"> Read tables</label>
            <label><input type="checkbox" data-pref="includeQuiz"> Read self-check quiz</label>
            <label><input type="checkbox" data-pref="quizPause"> Pause 4s before quiz answers</label>
            <hr>
            <label><input type="checkbox" data-pref="autoScroll"> Auto-scroll with audio</label>
            <label><input type="checkbox" data-pref="autoNext"> Auto-play next lecture</label>
            ${meta ? `<hr><a class="ab-pop-dl" href="${meta.audio}" download="${slug}.mp3">⬇ Download lecture MP3</a>` : ''}
            <div class="ab-pop-keys">Keys: Space play · ←/→ 10s · [/] section</div>
          </div>
        </div>
        <button type="button" class="ab-btn ab-close" data-act="hide" title="Hide player bar">▾</button>
      </div>
    </div>
  `;
  document.body.appendChild(bar);

  const elPlay = bar.querySelector('.ab-play');
  const elCur = bar.querySelector('.ab-cur');
  const elTot = bar.querySelector('.ab-tot');
  const elSecName = bar.querySelector('.ab-sec-name');
  const elFill = bar.querySelector('.ab-progress-fill');
  const elThumb = bar.querySelector('.ab-progress-thumb');
  const elTrackWrap = bar.querySelector('.ab-progress-wrap');
  const elChapters = bar.querySelector('.ab-chapters');
  const elTooltip = bar.querySelector('.ab-tooltip');
  const elSpeed = bar.querySelector('.ab-speed');
  const elPopover = bar.querySelector('.ab-popover');
  const elQuizToast = bar.querySelector('.ab-quiz-toast');
  const elQuizSec = bar.querySelector('.aqt-sec');

  // Sync checkboxes with prefs
  elPopover.querySelectorAll('input[data-pref]').forEach((cb) => {
    const key = cb.getAttribute('data-pref');
    cb.checked = !!prefs[key];
    cb.addEventListener('change', () => {
      prefs[key] = cb.checked;
      savePrefs(prefs);
      if (isPlaying && activeSegIdx >= 0 && !isSegmentEnabled(segments[activeSegIdx])) {
        skipToNextEnabled(activeSegIdx + 1);
      }
    });
  });

  // Render chapter tick marks on progress bar
  function renderChapterTicks() {
    elChapters.innerHTML = '';
    const dur = getDuration();
    if (!dur || !chapters.length) return;
    chapters.forEach((ch, idx) => {
      if (idx === 0) return;
      const pct = Math.min(99.5, Math.max(0.5, (ch.start / dur) * 100));
      const tick = document.createElement('span');
      tick.className = 'ab-chap-tick';
      tick.style.left = pct + '%';
      elChapters.appendChild(tick);
    });
  }

  function getDuration() {
    if (Number.isFinite(audio.duration) && audio.duration > 0) return audio.duration;
    return meta ? meta.duration : 0;
  }

  function getChapterAtTime(t) {
    let cur = chapters[0] || null;
    for (const ch of chapters) {
      if (ch.start <= t + 0.1) cur = ch;
      else break;
    }
    return cur;
  }

  // Floating hover "play from here" button on every [data-seg] element
  const jumpBtn = document.createElement('button');
  jumpBtn.type = 'button';
  jumpBtn.className = 'seg-jump-btn';
  jumpBtn.textContent = '▶';
  jumpBtn.title = 'Play lecture from here';
  let hoveredSegId = -1;
  document.body.appendChild(jumpBtn);

  function positionJumpBtn(targetEl, segId) {
    hoveredSegId = segId;
    const rect = targetEl.getBoundingClientRect();
    const top = window.scrollY + rect.top + Math.min(12, Math.max(2, rect.height / 2 - 11));
    const left = Math.max(6, window.scrollX + rect.left - 30);
    jumpBtn.style.top = `${top}px`;
    jumpBtn.style.left = `${left}px`;
    jumpBtn.classList.add('visible');
  }

  main.addEventListener('mouseover', (e) => {
    const segEl = e.target.closest('[data-seg]');
    if (!segEl) return;
    const id = Number(segEl.getAttribute('data-seg'));
    if (Number.isFinite(id)) positionJumpBtn(segEl, id);
  });

  main.addEventListener('mouseleave', (e) => {
    if (e.relatedTarget === jumpBtn) return;
    jumpBtn.classList.remove('visible');
  });

  jumpBtn.addEventListener('mouseleave', (e) => {
    if (e.relatedTarget && main.contains(e.relatedTarget)) return;
    jumpBtn.classList.remove('visible');
  });

  jumpBtn.addEventListener('click', () => {
    if (hoveredSegId >= 0) playFromSegment(hoveredSegId);
  });

  // Alt+click any segment to jump right there
  main.addEventListener('click', (e) => {
    if (!e.altKey) return;
    const segEl = e.target.closest('[data-seg]');
    if (!segEl) return;
    e.preventDefault();
    const id = Number(segEl.getAttribute('data-seg'));
    if (Number.isFinite(id)) playFromSegment(id);
  });

  // Pause auto-scroll briefly when the user scrolls manually
  let programmaticScroll = false;
  window.addEventListener('wheel', () => { userScrolledUntil = Date.now() + 8000; }, { passive: true });
  window.addEventListener('touchmove', () => { userScrolledUntil = Date.now() + 8000; }, { passive: true });

  // -------------------------------------------------------------------------
  // Highlighting & UI sync
  // -------------------------------------------------------------------------
  function showBar() {
    if (!barVisible) {
      barVisible = true;
      bar.classList.remove('hidden');
      document.body.classList.add('has-audio-bar');
      renderChapterTicks();
    }
  }

  function hideBar() {
    barVisible = false;
    bar.classList.add('hidden');
    document.body.classList.remove('has-audio-bar');
    closePopover();
  }

  function closePopover() {
    modeMenuOpen = false;
    elPopover.classList.add('hidden');
  }

  function setPlayingUI(playing) {
    isPlaying = playing;
    elPlay.textContent = playing ? '⏸' : '▶';
    if (topBtn) {
      topBtn.classList.toggle('playing', playing);
      topBtn.querySelector('.atb-ico').textContent = playing ? '⏸' : '▶';
      topBtn.querySelector('.atb-lbl').textContent = playing
        ? `Playing · ${fmtTime(audio.currentTime)}`
        : `Listen${meta ? ` · ${fmtMins(meta.duration)}` : ''}`;
    }
    if (heroBtn) {
      heroBtn.classList.toggle('playing', playing);
      heroBtn.querySelector('.ah-ico').textContent = playing ? '⏸' : '▶';
      if (heroStatus) {
        heroStatus.textContent = playing
          ? 'Playing lecture… (click to pause)'
          : (audio.currentTime > 3 ? `Resume lecture (${fmtTime(audio.currentTime)})` : 'Listen to this lecture');
      }
    }
  }

  function highlightSegment(idx, forceScroll = false) {
    if (idx === activeSegIdx && !forceScroll) return;

    if (activeSegIdx >= 0 && segEls.has(activeSegIdx)) {
      segEls.get(activeSegIdx).forEach((el) => el.classList.remove('tts-active'));
    }
    activeSegIdx = idx;

    if (idx < 0 || !segments[idx]) return;
    const seg = segments[idx];
    const els = segEls.get(seg.id) || [];

    // Automatically open <details> when reading a quiz answer
    if (seg.kind === 'quiz-a') {
      els.forEach((el) => {
        const det = el.closest('details');
        if (det && !det.open) det.open = true;
      });
    }

    els.forEach((el) => el.classList.add('tts-active'));

    // Highlight matching TOC link
    document.querySelectorAll('.toc a.tts-toc-active').forEach((a) => a.classList.remove('tts-toc-active'));
    if (seg.sectionId && seg.sectionId !== 'top') {
      const tocLink = document.querySelector(`.toc a[href="#${CSS.escape(seg.sectionId)}"]`);
      if (tocLink) tocLink.classList.add('tts-toc-active');
    }

    // Smooth auto-scroll
    if (els[0] && (forceScroll || (prefs.autoScroll && Date.now() > userScrolledUntil))) {
      const rect = els[0].getBoundingClientRect();
      const vh = window.innerHeight;
      const outOfComfortZone = rect.top < 80 || rect.bottom > vh - 130;
      if (forceScroll || outOfComfortZone) {
        programmaticScroll = true;
        els[0].scrollIntoView({ behavior: 'smooth', block: 'center' });
        setTimeout(() => { programmaticScroll = false; }, 600);
      }
    }
  }

  function updateProgressUI() {
    const dur = getDuration();
    const cur = audio.currentTime || 0;
    const pct = dur > 0 ? Math.min(100, Math.max(0, (cur / dur) * 100)) : 0;
    elCur.textContent = fmtTime(cur);
    if (dur > 0) elTot.textContent = fmtTime(dur);
    elFill.style.width = pct + '%';
    elThumb.style.left = pct + '%';
    const ch = getChapterAtTime(cur);
    if (ch) elSecName.textContent = ch.title;
    if (isPlaying && topBtn) {
      topBtn.querySelector('.atb-lbl').textContent = `Playing · ${fmtTime(cur)}`;
    }
  }

  // -------------------------------------------------------------------------
  // Quiz think-pause handling
  // -------------------------------------------------------------------------
  function cancelQuizPause() {
    if (quizTimer) {
      clearInterval(quizTimer);
      quizTimer = null;
    }
    quizPendingAnswerIdx = -1;
    elQuizToast.classList.add('hidden');
  }

  function startQuizPause(answerIdx) {
    cancelQuizPause();
    audio.pause();
    setPlayingUI(false);
    quizPendingAnswerIdx = answerIdx;
    quizCountdown = 4;
    elQuizSec.textContent = String(quizCountdown);
    elQuizToast.classList.remove('hidden');

    quizTimer = setInterval(() => {
      quizCountdown -= 1;
      if (quizCountdown <= 0) {
        revealQuizAnswerNow();
      } else {
        elQuizSec.textContent = String(quizCountdown);
      }
    }, 1000);
  }

  function revealQuizAnswerNow() {
    const idx = quizPendingAnswerIdx;
    cancelQuizPause();
    if (idx >= 0 && segments[idx]) {
      // Open parent <details> and jump directly to answer start
      const els = segEls.get(segments[idx].id) || [];
      els.forEach((el) => {
        const det = el.closest('details');
        if (det) det.open = true;
      });
      audio.currentTime = segments[idx].start;
      highlightSegment(idx, true);
      startPlayback();
    }
  }

  elQuizToast.querySelector('.aqt-reveal').addEventListener('click', revealQuizAnswerNow);
  elQuizToast.querySelector('.aqt-stay').addEventListener('click', () => {
    cancelQuizPause();
  });

  // -------------------------------------------------------------------------
  // Playback engine
  // -------------------------------------------------------------------------
  function skipToNextEnabled(fromIdx) {
    const nextIdx = findNextEnabledIndex(fromIdx);
    if (nextIdx === -1) {
      audio.pause();
      setPlayingUI(false);
      onLectureFinished();
      return;
    }
    audio.currentTime = segments[nextIdx].start;
    highlightSegment(nextIdx);
  }

  function tick() {
    if (!isPlaying) return;
    const t = audio.currentTime;
    updateProgressUI();

    if (segments.length) {
      const idx = findSegmentAtTime(t);
      const seg = segments[idx];

      // Check quiz-q end -> trigger 4s think pause before quiz-a
      if (
        prefs.quizPause &&
        seg &&
        seg.kind === 'quiz-q' &&
        pausedQuizSegId !== seg.id &&
        t >= seg.end - 0.06 &&
        idx + 1 < segments.length &&
        segments[idx + 1].kind === 'quiz-a'
      ) {
        pausedQuizSegId = seg.id;
        highlightSegment(idx);
        startQuizPause(idx + 1);
        return;
      }

      // If current segment is disabled by user toggles, seamlessly skip ahead
      // (unless the user explicitly clicked this specific segment to hear it)
      if (seg && !isSegmentEnabled(seg) && seg.id !== explicitOverrideSegId) {
        skipToNextEnabled(idx + 1);
      } else {
        if (seg && seg.id !== explicitOverrideSegId) explicitOverrideSegId = -1;
        highlightSegment(idx);
      }
    }

    // Periodically persist position (every 3s)
    const now = Date.now();
    if (now - lastSavedAt > 3000) {
      lastSavedAt = now;
      savePos(slug, {
        time: audio.currentTime,
        duration: getDuration(),
        updatedAt: now,
      });
    }

    rafId = requestAnimationFrame(tick);
  }

  function startPlayback() {
    showBar();
    cancelQuizPause();
    if (usingFallbackTTS) {
      startFallbackTTS();
      return;
    }
    // Make sure we don't start inside a disabled segment (unless explicitly clicked)
    if (segments.length) {
      const idx = findSegmentAtTime(audio.currentTime);
      if (idx >= 0 && !isSegmentEnabled(segments[idx]) && segments[idx].id !== explicitOverrideSegId) {
        const nextIdx = findNextEnabledIndex(idx);
        if (nextIdx >= 0) audio.currentTime = segments[nextIdx].start;
      }
    }
    audio.playbackRate = prefs.speed;
    audio.play().then(() => {
      setPlayingUI(true);
      if (rafId) cancelAnimationFrame(rafId);
      rafId = requestAnimationFrame(tick);
      setupMediaSession();
    }).catch(() => {
      setPlayingUI(false);
      elSecName.textContent = 'Ready — click ▶ to play';
    });
  }

  function pausePlayback() {
    cancelQuizPause();
    if (usingFallbackTTS) {
      stopFallbackTTS();
      return;
    }
    audio.pause();
    if (rafId) cancelAnimationFrame(rafId);
    setPlayingUI(false);
    savePos(slug, { time: audio.currentTime, duration: getDuration(), updatedAt: Date.now() });
  }

  function togglePlayback() {
    if (isPlaying) {
      pausePlayback();
    } else {
      if (audio.currentTime === 0 && canResume && activeSegIdx === -1) {
        audio.currentTime = savedInit.time;
      }
      startPlayback();
    }
  }

  function playFromSegment(segId) {
    const idx = segments.findIndex((s) => s.id === segId);
    if (idx < 0) return;
    pausedQuizSegId = -1;
    explicitOverrideSegId = segId;
    if (!usingFallbackTTS) {
      audio.currentTime = segments[idx].start;
      highlightSegment(idx, true);
      startPlayback();
    } else {
      wsQueueIdx = idx;
      startFallbackTTS();
    }
  }

  function seekBy(deltaSec) {
    if (usingFallbackTTS) return;
    cancelQuizPause();
    pausedQuizSegId = -1;
    const dur = getDuration();
    audio.currentTime = Math.min(Math.max(0, audio.currentTime + deltaSec), Math.max(0, dur - 0.1));
    updateProgressUI();
    highlightSegment(findSegmentAtTime(audio.currentTime));
  }

  function jumpChapter(dir) {
    if (!chapters.length || usingFallbackTTS) return;
    cancelQuizPause();
    pausedQuizSegId = -1;
    const t = audio.currentTime;
    let curIdx = 0;
    for (let i = 0; i < chapters.length; i++) {
      if (chapters[i].start <= t + 0.5) curIdx = i;
    }
    let targetIdx;
    if (dir < 0) {
      // If more than 3s into current section, restart current section; otherwise go previous
      targetIdx = (t - chapters[curIdx].start > 3) ? curIdx : Math.max(0, curIdx - 1);
    } else {
      targetIdx = Math.min(chapters.length - 1, curIdx + 1);
    }
    audio.currentTime = chapters[targetIdx].start;
    updateProgressUI();
    highlightSegment(findSegmentAtTime(audio.currentTime), true);
  }

  function onLectureFinished() {
    savePos(slug, { time: getDuration(), duration: getDuration(), updatedAt: Date.now() });
    if (prefs.autoNext) {
      const nextHref = getNextLectureHref();
      if (nextHref) {
        try { sessionStorage.setItem(AUTOPLAY_KEY, '1'); } catch {}
        location.href = nextHref;
      }
    }
  }

  audio.addEventListener('loadedmetadata', () => {
    renderChapterTicks();
    updateProgressUI();
  });

  audio.addEventListener('ended', () => {
    if (rafId) cancelAnimationFrame(rafId);
    setPlayingUI(false);
    onLectureFinished();
  });

  audio.addEventListener('error', () => {
    if (!usingFallbackTTS && 'speechSynthesis' in window) {
      usingFallbackTTS = true;
      elSecName.textContent = 'Browser TTS fallback';
    }
  });

  // -------------------------------------------------------------------------
  // Fallback Web Speech API (only used if MP3 file is missing)
  // -------------------------------------------------------------------------
  function stopFallbackTTS() {
    try { window.speechSynthesis.cancel(); } catch {}
    setPlayingUI(false);
  }

  function startFallbackTTS() {
    if (!('speechSynthesis' in window)) return;
    window.speechSynthesis.cancel();
    const allSegEls = Array.from(document.querySelectorAll('[data-seg]'));
    if (!allSegEls.length) return;
    setPlayingUI(true);
    const speakNext = () => {
      if (!isPlaying || wsQueueIdx >= allSegEls.length) {
        setPlayingUI(false);
        return;
      }
      const el = allSegEls[wsQueueIdx++];
      const txt = el.textContent.trim();
      if (!txt) { speakNext(); return; }
      const u = new SpeechSynthesisUtterance(txt);
      u.lang = 'en-US';
      u.rate = prefs.speed;
      u.onend = speakNext;
      window.speechSynthesis.speak(u);
    };
    speakNext();
  }

  // -------------------------------------------------------------------------
  // MediaSession (hardware media keys, headphones, OS audio controls)
  // -------------------------------------------------------------------------
  function setupMediaSession() {
    if (!('mediaSession' in navigator) || !meta) return;
    try {
      navigator.mediaSession.metadata = new MediaMetadata({
        title: meta.title,
        artist: 'CySec P1 Study Notes',
        album: 'Cybersecurity Part 1',
      });
      navigator.mediaSession.setActionHandler('play', startPlayback);
      navigator.mediaSession.setActionHandler('pause', pausePlayback);
      navigator.mediaSession.setActionHandler('seekbackward', () => seekBy(-10));
      navigator.mediaSession.setActionHandler('seekforward', () => seekBy(10));
      navigator.mediaSession.setActionHandler('previoustrack', () => jumpChapter(-1));
      navigator.mediaSession.setActionHandler('nexttrack', () => jumpChapter(1));
    } catch {}
  }

  // -------------------------------------------------------------------------
  // Wire up buttons, scrubber, keyboard shortcuts
  // -------------------------------------------------------------------------
  if (topBtn) topBtn.addEventListener('click', togglePlayback);
  if (heroBtn) heroBtn.addEventListener('click', togglePlayback);

  bar.addEventListener('click', (e) => {
    const btn = e.target.closest('[data-act]');
    if (!btn) return;
    const act = btn.getAttribute('data-act');
    if (act === 'toggle') togglePlayback();
    else if (act === 'back-10') seekBy(-10);
    else if (act === 'fwd-10') seekBy(10);
    else if (act === 'prev-sec') jumpChapter(-1);
    else if (act === 'next-sec') jumpChapter(1);
    else if (act === 'hide') hideBar();
    else if (act === 'mode') {
      modeMenuOpen = !modeMenuOpen;
      elPopover.classList.toggle('hidden', !modeMenuOpen);
    } else if (act === 'speed') {
      const idx = SPEEDS.indexOf(prefs.speed);
      prefs.speed = SPEEDS[(idx + 1) % SPEEDS.length];
      savePrefs(prefs);
      audio.playbackRate = prefs.speed;
      elSpeed.textContent = `${prefs.speed}×`;
    }
  });

  // Close mode popover on outside click
  document.addEventListener('click', (e) => {
    if (modeMenuOpen && !e.target.closest('.ab-mode-wrap')) closePopover();
  });

  // Progress bar scrub + hover chapter tooltip
  let scrubbing = false;
  function timeFromPointer(clientX) {
    const rect = elTrackWrap.getBoundingClientRect();
    const ratio = Math.min(1, Math.max(0, (clientX - rect.left) / rect.width));
    return ratio * getDuration();
  }

  function showTooltip(clientX) {
    const dur = getDuration();
    if (!dur) return;
    const rect = elTrackWrap.getBoundingClientRect();
    const x = Math.min(rect.width, Math.max(0, clientX - rect.left));
    const t = (x / rect.width) * dur;
    const ch = getChapterAtTime(t);
    elTooltip.textContent = ch ? `${fmtTime(t)} · ${ch.title}` : fmtTime(t);
    elTooltip.style.left = `${x}px`;
    elTooltip.classList.remove('hidden');
  }

  elTrackWrap.addEventListener('pointerdown', (e) => {
    if (usingFallbackTTS) return;
    scrubbing = true;
    elTrackWrap.setPointerCapture(e.pointerId);
    cancelQuizPause();
    pausedQuizSegId = -1;
    audio.currentTime = timeFromPointer(e.clientX);
    updateProgressUI();
    highlightSegment(findSegmentAtTime(audio.currentTime));
    showTooltip(e.clientX);
  });

  elTrackWrap.addEventListener('pointermove', (e) => {
    showTooltip(e.clientX);
    if (!scrubbing) return;
    audio.currentTime = timeFromPointer(e.clientX);
    updateProgressUI();
    highlightSegment(findSegmentAtTime(audio.currentTime));
  });

  elTrackWrap.addEventListener('pointerup', () => { scrubbing = false; });
  elTrackWrap.addEventListener('pointerleave', () => {
    if (!scrubbing) elTooltip.classList.add('hidden');
  });

  // Keyboard shortcuts
  document.addEventListener('keydown', (e) => {
    const tag = (e.target && e.target.tagName) || '';
    if (/INPUT|TEXTAREA|SELECT|BUTTON|A/.test(tag) || e.metaKey || e.ctrlKey || e.altKey) return;
    if (!barVisible && e.code !== 'Space') return;
    if (e.code === 'Space' && barVisible) {
      e.preventDefault();
      togglePlayback();
    } else if (e.code === 'ArrowLeft' && barVisible) {
      e.preventDefault();
      seekBy(-10);
    } else if (e.code === 'ArrowRight' && barVisible) {
      e.preventDefault();
      seekBy(10);
    } else if (e.key === '[' && barVisible) {
      e.preventDefault();
      jumpChapter(-1);
    } else if (e.key === ']' && barVisible) {
      e.preventDefault();
      jumpChapter(1);
    }
  });

  // Auto-start if navigated via #listen or auto-advance
  const wantsAutoplay = (() => {
    try {
      const flag = sessionStorage.getItem(AUTOPLAY_KEY);
      if (flag) { sessionStorage.removeItem(AUTOPLAY_KEY); return true; }
    } catch {}
    return location.hash === '#listen';
  })();

  if (wantsAutoplay) {
    showBar();
    if (canResume) audio.currentTime = savedInit.time;
    startPlayback();
  }
})();
