(() => {
  const host = location.hostname;
  if (host !== "youtube.com" && !host.endsWith(".youtube.com")) return;

  // Prefer the browser's built-in HLS/file path on iPhone. A page-managed
  // MediaSource blob cannot be opened by AVPlayer after WebKit suspends.
  if (location.pathname === "/watch" && !location.search.includes("uplayer_web=1") &&
      document.createElement("video").canPlayType?.("application/vnd.apple.mpegurl")) {
    for (const name of ["ManagedMediaSource", "MediaSource", "WebKitMediaSource"]) {
      if (Object.getOwnPropertyDescriptor(window,name)?.configurable) delete window[name];
    }
  }

  // The page can autoplay before AVPlayer is ready. Keep a single audio
  // owner, including when a page script tries to restart a paused video.
  window.uOwner = location.pathname === "/watch" && !location.search.includes("uplayer_web=1")
    ? "preparing" : "web";
  function suppress(e) {
    if (window.uOwner === "web" || e.target?.tagName !== "VIDEO") return;
    if (!e.target.muted) e.target.muted = true;
    if (window.uOwner === "native" && !e.target.paused) e.target.pause();
  }
  for (const event of ["loadstart","play","playing","volumechange"]) {
    document.addEventListener(event,suppress,true);
  }

  // Only retry a transition pause once, never a later lock-screen pause.
  let interrupted = null;
  window.uCancelLockRetry = () => { interrupted = null; };
  document.addEventListener("visibilitychange", () => {
    const v = [...document.querySelectorAll("video")].find(item => !item.paused && !item.ended);
    interrupted = document.hidden && v ? { video: v, time: Date.now() } : null;
  }, true);
  document.addEventListener("pause", e => {
    const v = e.target;
    if (interrupted?.video !== v || !document.hidden || Date.now() - interrupted.time > 800) return;
    interrupted = null;
    if (!v.ended && !v.error && !v.seeking && !v.muted) {
      v.play().catch(err => window.webkit.messageHandlers.playback.postMessage({log:"Lock resume " + err.name}));
    }
  }, true);

  // Keep the page's own visibility handlers from pausing on lock.
  // This cannot override iOS process suspension.
  for (const event of ["visibilitychange", "webkitvisibilitychange"]) {
    document.addEventListener(event, e => e.stopImmediatePropagation(), true);
  }

  // YouTube leaves the overlay mounted between ads. Its presence alone
  // is not an indication that the currently playing audio is an ad.
  window.uAd = () => !!document.querySelector(".ad-showing, .ad-interrupting");
  const muted = new Map();
  let previous = "";
  function inspect() {
    const video = document.querySelector("video.html5-main-video") || document.querySelector("video");
    const ad = window.uAd();
    for (const [item, original] of muted) {
      if (!ad || item !== video) {
        item.muted = original;
        muted.delete(item);
      }
    }
    if (ad && video) {
      if (!muted.has(video)) muted.set(video, video.muted);
      if (!video.muted) video.muted = true;
      const skip = document.querySelector(".ytp-skip-ad-button, .ytp-ad-skip-button, .ytp-ad-skip-button-modern");
      if (skip && skip.getClientRects().length) skip.click();
    }
    const status = ad ? "Ad detected · waiting" : !video ? "Filter active" :
      video.paused ? "Paused" : "Playing";
    if (status !== previous) {
      previous = status;
      window.webkit.messageHandlers.playback.postMessage(status);
    }
  }
  const style = document.createElement("style");
  style.textContent = "ytm-promoted-sparkles-web-renderer,ytm-ad-slot-renderer,ytd-ad-slot-renderer,#player-ads,.ytp-ad-overlay-container{display:none!important}";
  document.addEventListener("DOMContentLoaded", () => document.head.append(style));
  new MutationObserver(inspect).observe(document, {
    subtree: true, childList: true, attributes: true, attributeFilter: ["class"]
  });
  for (const name of ["play", "playing", "pause", "volumechange"]) {
    document.addEventListener(name, inspect, true);
  }
  inspect();
})();


if (typeof navigator !== "undefined" && /(^|\.)youtube\.com$/.test(location.hostname)) {
  const send = data => window.webkit.messageHandlers.playback.postMessage(data);
  const current = () => {
    const videos = [...document.querySelectorAll("video")];
    return videos.find(v => !v.paused && !v.ended) ||
      document.querySelector("video.html5-main-video") || videos[0];
  };
  function audible(v) {
    if (!v || window.uAd() || window.uOwner !== "web") return;
    if (v.muted) v.muted = false;
    if (v.volume === 0) v.volume = 1;
  }
  window.uStart = async () => {
    const v = current();
    if (!v || v.ended || window.uOwner === "native") return;
    if (window.uOwner !== "web") v.muted = true;
    v.playsInline = true;
    audible(v);
    if (v.paused) await v.play();
  };
  function snapshot() {
    const v = current();
    if (v && !v.paused && !window.uAd()) audible(v);
    const ad = window.uAd();
    if (window.uOwner === "web" && !ad && Number.isFinite(v?.duration) && v.duration > 0) {
      try {
        navigator.mediaSession?.setPositionState?.({duration:v.duration,
          position:Math.max(0,Math.min(v.currentTime,v.duration)),playbackRate:v.playbackRate || 1});
      } catch {}
    }
    const meta = navigator.mediaSession?.metadata;
    const art = meta?.artwork?.at(-1)?.src || document.querySelector('meta[property="og:image"]')?.content;
    send({title: meta?.title || document.title.replace(/ - YouTube$/, ""),
      artist: meta?.artist || "", artwork: art || "", playing: window.uOwner === "web" && !!v && !v.paused && !v.muted && v.volume !== 0,
      position: !ad && window.uOwner === "web" ? v?.currentTime || 0 : 0, duration: !ad && Number.isFinite(v?.duration) ? v.duration : 0,
      available: !!v});
  }
  function configureAudio() {
    try { if (navigator.audioSession && navigator.audioSession.type !== "playback") navigator.audioSession.type = "playback"; }
    catch (e) { send({log: "Audio session " + e.name}); }
    for (const action of ["play","pause","previoustrack","nexttrack","seekto"]) {
      try {
        navigator.mediaSession?.setActionHandler(action, info => {
          const v = current();
          if (!v) return;
          if (window.uOwner !== "web") return;
          if (action === "play") {
            send({remotePlay:true});
            window.uStart().catch(e => send({error:e.message}));
          }
          else if (action === "pause") { window.uCancelLockRetry(); send({remotePlay:false}); v.pause(); }
          else if (action === "seekto") v.currentTime = info.seekTime;
          else send({step:action === "nexttrack" ? 1 : -1});
        });
      } catch {}
    }
  }
  window.uRelease = async (position,play) => {
    if (window.uOwner === "native") return;
    configureAudio();
    await window.uTransfer(position,play,"web");
    snapshot();
  };
  window.uControl = async (action, value) => {
    const v = current();
    if (!v) return false;
    try {
      if (action === "play") await window.uStart();
      else if (action === "pause") { window.uCancelLockRetry(); v.pause(); }
      else if (action === "toggle") {
        if (v.paused || v.muted || v.volume === 0) await window.uStart(); else v.pause();
      } else if (action === "seek") v.currentTime = value;

      snapshot();
    } catch (e) { send({log:"control " + e.name}); return false; }
    return true;
  };
  for (const event of ["playing","pause","loadedmetadata","ended"]) {
    document.addEventListener(event, () => {
      if (event === "playing" && window.uOwner === "web") { audible(current()); configureAudio(); }
      if (event === "ended" && window.uOwner === "web" && !document.querySelector(".ad-showing, .ad-interrupting")) send({step:1,ended:true});
      send({log:event + " " + document.visibilityState});
      snapshot();
    }, true);
  }
  setInterval(() => { if (window.uOwner === "web") snapshot(); }, 1000);
}

if (typeof navigator !== "undefined" && /(^|\.)youtube\.com$/.test(location.hostname)) {
  window.uSource = () => {
    if (document.querySelector(".ad-showing, .ad-interrupting")) return null;
    const v = document.querySelector("video.html5-main-video") || document.querySelector("video");
    if (!v || v.ended) return null;
    const player = document.querySelector("#movie_player");
    const payload = player?.getPlayerResponse?.();
    const data = payload?.streamingData || window.ytInitialPlayerResponse?.streamingData;
    const sources = [...(v.querySelectorAll?.("source[src]") || [])].map(s => s.src);
    const manifests = (window.performance?.getEntriesByType("resource") || [])
      .map(e => e.name).filter(s => s.includes(".googlevideo.com/api/manifest/hls_")).reverse();
    const audio = (data?.adaptiveFormats || []).filter(f => f.mimeType?.startsWith("audio/mp4")).map(f => f.url);
    const combined = (data?.formats || []).filter(f => f.mimeType?.startsWith("video/mp4") && (f.audioQuality || f.mimeType.includes("mp4a"))).map(f => f.url);
    const urls = [...new Set([...audio, data?.hlsManifestUrl, ...combined, v.currentSrc, ...sources, ...manifests].filter(url => url?.startsWith("https://")))];
    if (!urls.length) return {urls,blob:!!v.currentSrc?.startsWith("blob:"),mse:!!v.srcObject};
    return {url:urls[0],urls,position:v.currentTime,playing:!v.paused};
  };
  window.uTransfer = (position, play, owner = play ? "web" : "native") => {
    window.uOwner = owner;
    const v = document.querySelector("video.html5-main-video") || document.querySelector("video");
    if (!v) return;
    if (!window.uAd() && Number.isFinite(position) && Number.isFinite(v.duration) && v.currentTime !== position) {
      v.currentTime = Math.max(0, Math.min(v.duration, position));
    }
    if (owner === "native") v.muted = true;
    if (play) return window.uStart();
    v.pause();
    for (const other of document.querySelectorAll("video")) if (!other.paused) other.pause();
  };
}

// Let Swift start preparing audio on the first usable source, including
// streams whose URL becomes available before loadedmetadata.
if (window.uOwner === "preparing" && window.uSource) {
  let announced = false;
  function announceSource() {
    if (announced || window.uOwner !== "preparing" || !window.uSource()?.urls?.length) return;
    announced = true;
    window.webkit.messageHandlers.playback.postMessage({sourceReady:true});
  }
  for (const event of ["DOMContentLoaded","loadstart","loadedmetadata","canplay"]) {
    document.addEventListener(event,announceSource,true);
  }
  if (typeof setTimeout === "function") {
    for (const ms of [125,250,425,650,850,1050,1450,1700,2000]) setTimeout(announceSource,ms);
  }
}
