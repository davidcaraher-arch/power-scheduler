// ==UserScript==
// @name         YouTube night quality
// @namespace    https://github.com/davidcaraher-arch/power-scheduler
// @version      1.0
// @description  Lowers YouTube video quality during night hours to save battery (e.g. when falling asleep to videos). Works in Firefox, Chrome, Edge and Brave.
// @author       davidcaraher-arch
// @license      MIT
// @match        https://www.youtube.com/*
// @grant        none
// @run-at       document-idle
// ==/UserScript==

(() => {
  // ---- Settings: edit these ----
  const NIGHT_START = '22:30';     // 24-hour clock
  const NIGHT_END = '07:30';
  const NIGHT_QUALITY = 'medium';  // large=480p, medium=360p, small=240p, tiny=144p
  // -------------------------------

  const ORDER = ['highres', 'hd2160', 'hd1440', 'hd1080', 'hd720', 'large', 'medium', 'small', 'tiny'];
  const toMin = s => { const [h, m] = s.split(':').map(Number); return h * 60 + m; };
  const isNight = () => {
    const d = new Date(), n = d.getHours() * 60 + d.getMinutes(), s = toMin(NIGHT_START), e = toMin(NIGHT_END);
    return s > e ? (n >= s || n < e) : (n >= s && n < e);
  };
  let done = '';
  function apply() {
    if (!isNight()) { done = ''; return; }
    const p = document.getElementById('movie_player');
    if (!p || typeof p.setPlaybackQualityRange !== 'function' || !p.getAvailableQualityLevels) return;
    const id = (p.getVideoData && p.getVideoData().video_id) || location.href;
    if (done === id) return;
    const levels = p.getAvailableQualityLevels();
    if (!levels || !levels.length) return;
    const want = ORDER.indexOf(NIGHT_QUALITY);
    const q = ORDER.slice(want).find(l => levels.includes(l)) || levels[levels.length - 2] || levels[0];
    p.setPlaybackQualityRange(q, q);
    if (p.setPlaybackQuality) p.setPlaybackQuality(q);
    done = id;
  }
  setInterval(apply, 3000);
  document.addEventListener('yt-navigate-finish', () => { done = ''; setTimeout(apply, 1000); });
})();
