(() => {
  if (location.origin !== "https://music.youtube.com") return;
  const valid = id => typeof id === "string" && /^[\w-]{11}$/.test(id);
  const post = data => window.webkit.messageHandlers.musicSelection.postMessage(data);
  const text = v => v?.runs?.map(r=>r.text).join("") || v?.simpleText;
  const rows = () => [...document.querySelectorAll("ytmusic-player-queue-item,ytmusic-playlist-panel-video-renderer")];
  const watch = () => location.pathname === "/watch" ? new URL(location.href).searchParams.get("v") : null;
  let active = null, state = null, drag = null, pending = null, expected = null;
  let armed = valid(watch());
  function lengthOf(d) {
    const value = text(d?.lengthText);
    if (!/^(?:\d+:)?\d{1,2}:\d{2}$/.test(value || "")) return 0;
    return value.split(":").reduce((n,s)=>n*60+Number(s),0);
  }
  function song(row) {
    const d = row?.data;
    if (!valid(d?.videoId)) return null;
    return {id:d.videoId,seconds:String(lengthOf(d)),title:text(d.title)||"YouTube Music",artist:text(d.shortBylineText)||text(d.longBylineText)||"YouTube Music"};
  }
  function inspect() {
    if (!armed && !expected) return;
    const selected = document.querySelector("ytmusic-player-queue-item[selected],ytmusic-playlist-panel-video-renderer[selected]") ||
      rows().find(row=>row.data?.selected || row.hasAttribute("selected"));
    const id = selected?.data?.videoId || watch();
    if (!valid(id) || id === active) return;
    if (expected && id !== expected) return;
    if (watch() && watch() !== id) return;
    const bar = document.querySelector("ytmusic-player-bar");
    const title = bar?.querySelector(".title")?.textContent?.trim();
    if (!selected && !title) return;
    const track = song(selected) || {id,title,artist:bar?.querySelector(".byline")?.textContent?.trim() || "YouTube Music"};
    active = id;
    if (expected === id) { expected = null; return; }
    const explicit = new URL(location.href).searchParams.get("list");
    const playlist = explicit && !explicit.startsWith("RD");
    const tracks = rows().filter(row=>{
      if (playlist || row===selected) return true;
      const type = row.data?.navigationEndpoint?.watchEndpoint?.watchEndpointMusicSupportedConfigs?.watchEndpointMusicConfig?.musicVideoType;
      return ["MUSIC_VIDEO_TYPE_ATV","MUSIC_VIDEO_TYPE_OMV"].includes(type);
    }).map(song).filter(Boolean).slice(0,500);
    post({id,tracks:tracks.some(t=>t.id===id)?tracks:[track]});
  }
  function command(action,value=0) { post({action,value}); }
  function stop(event) { event.preventDefault(); event.stopImmediatePropagation(); }
  document.addEventListener("click", event => {
    if (!event.isTrusted) return;
    const t = event.target;
    if (t.closest("ytmusic-responsive-list-item-renderer,ytmusic-two-row-item-renderer,ytmusic-card-shelf-renderer,ytmusic-play-button-renderer,ytmusic-player-queue-item,ytmusic-player-bar,ytmusic-player-controls,a[href*='/watch?'],[aria-label*=Play]")) {
      armed = true;
      expected = null;
    }
    if (t.closest("#play-pause-button,#play-pause-button-mweb,.play-pause-button,ytmusic-player .ytp-play-button")) {
      if (active) { stop(event); command("toggle"); }
      else { armed=true; inspect(); }
      return;
    }
    if (t.closest(".next-button,.previous-button")) {
      if (active) { stop(event); command(t.closest(".next-button") ? "next":"previous"); }
      return;
    }
    if (t.closest(".repeat,.repeat-button,.expand-repeat")) command("repeat");
    if (t.closest(".shuffle,.shuffle-button,.expand-shuffle")) command("shuffle");
    if (t.closest("ytmusic-player-bar #progress-bar,ytmusic-player-controls #progress-bar,ytmusic-player-page #progress-bar")) stop(event);
  },true);
  function seek(event) {
    const box = drag.getBoundingClientRect();
    if (box.width && state?.duration) {
      const value = state.duration*Math.max(0,Math.min(1,(event.clientX-box.left)/box.width));
      drag.value = value;
      return value;
    }
  }
  document.addEventListener("pointerdown",e=>{
    const slider = e.target.closest("ytmusic-player-bar #progress-bar,ytmusic-player-controls #progress-bar,ytmusic-player-page #progress-bar");
    if (!slider || !state?.duration) return;
    stop(e); drag=slider; drag.setPointerCapture?.(e.pointerId); seek(e);
  },true);
  document.addEventListener("pointermove",e=>{ if(drag){stop(e);seek(e);} },true);
  document.addEventListener("pointercancel",()=>{drag=null;},true);
  document.addEventListener("pointerup",e=>{
    if (!drag) return;
    stop(e); const value=seek(e); drag=null;
    if (Number.isFinite(value)) command("seek",value);
  },true);
  const clock = s => Math.floor(s/60)+":"+String(Math.floor(s%60)).padStart(2,"0");
  function paint() {
    if (!state) return;
    if (active !== state.id && !expected) return;
    for (const b of document.querySelectorAll("#play-pause-button,#play-pause-button-mweb")) {
      b.toggleAttribute("data-up-playing",state.playing);
      const label = state.playing ? "Pause":"Play";
      if (b.title!==label) { b.title=label; b.setAttribute("aria-label",label); }
    }
    const duration = state.duration || lengthOf(rows().find(row=>row.data?.videoId===state.id)?.data);
    const total = duration ? clock(Math.round(duration)) : "–:––";
    for (const t of document.querySelectorAll("ytmusic-player-controls .total-time,ytmusic-player-bar .total-time")) {
      if (!t.childElementCount && t.textContent!==total) t.textContent=total;
    }
    if (drag || !duration) return;
    for (const s of document.querySelectorAll("ytmusic-player-bar #progress-bar,ytmusic-player-controls #progress-bar,ytmusic-player-page #progress-bar")) {
      if (s.disabled) s.disabled=false;
      if (s.max!==duration) s.max=duration;
      if (s.value!==state.position) s.value=state.position;
    }
    for (const t of document.querySelectorAll("ytmusic-player-bar .time-info,ytmusic-player-controls .current-time,ytmusic-player-bar .current-time,ytmusic-player-bar .time-info-mweb")) {
      if (t.childElementCount) continue;
      const label=clock(state.position)+(t.textContent.includes("/")?" / "+total:"");
      if (t.textContent!==label) t.textContent=label;
    }
  }
  window.uNativeState = next => {
    const changed = state?.id !== next.id;
    state = next;
    document.documentElement?.toggleAttribute("data-up-active",true);
    if (changed && valid(next.id)) {
      document.documentElement?.style.setProperty("--up-art","url(https://i.ytimg.com/vi/"+next.id+"/hqdefault.jpg)");
    }
    if (changed && active !== next.id && valid(next.id)) {
      expected=next.id;
      const items = rows();
      const target = items.findIndex(r=>r.data?.videoId===next.id);
      const current = items.findIndex(r=>r.data?.videoId===active);
      const step = target - current;
      const button = current >= 0 && target >= 0 && Math.abs(step)===1 ?
        document.querySelector(step===1 ? "ytmusic-player-controls .next-button":"ytmusic-player-controls .previous-button") : null;
      const navigate = () => {
        if (expected !== next.id || active===next.id) return;
        const endpoint = items[target]?.data?.navigationEndpoint || {watchEndpoint:{videoId:next.id}};
        document.querySelector("ytmusic-app")?.dispatchEvent(new CustomEvent("yt-navigate",{
          bubbles:true,composed:true,detail:{endpoint}
        }));
      };
      clearTimeout(pending);
      if (button && !button.disabled) {
        button.click();
        pending=setTimeout(()=>{
          inspect();
          if (watch()!==next.id) navigate();
        },800);
      } else navigate();
    }
    paint();
  };
  document.addEventListener("DOMContentLoaded",()=>{
    const style=document.createElement("style");
    style.textContent=`
      html[data-up-active] ytmusic-player #movie_player:is(.ad-showing,.ad-interrupting)::after {
        content:"";position:absolute;inset:0;background:#111 var(--up-art) center/cover no-repeat;
        z-index:9999;pointer-events:none;
      }
      html[data-up-active] ytmusic-player .ytp-large-play-button, html[data-up-active] yt-bubble-hint-renderer {display:none!important}
      [data-up-playing] { position:relative!important }
      [data-up-playing] svg,[data-up-playing] yt-icon { visibility:hidden!important }
      [data-up-playing]::after { content:""; position:absolute; inset:32% 36%; pointer-events:none; background:linear-gradient(to right,currentColor 34%,transparent 34% 66%,currentColor 66%) }
      ytmusic-player-bar #progress-bar,ytmusic-player-controls #progress-bar,ytmusic-player-page #progress-bar {pointer-events:auto!important;touch-action:none!important}
    `;
    document.head.append(style);
  },{once:true});
  document.addEventListener("yt-navigate-finish",()=>{inspect();paint();});
  // Native position changes already paint the playing state. Poll only to
  // catch Music queue changes and restore controls replaced by the site.
  setInterval(()=>{
    if (document.hidden) return;
    inspect();
    if (state && (!state.playing || expected)) paint();
  },350);
})();

(() => {
  if (location.origin !== "https://music.youtube.com" || !document.createElement) return;
  const css = document.createElement("style");
  const ads = document.createElement("style");
  ads.textContent = "ytmusic-ad-slot-renderer,ytmusic-display-ad-renderer,ytmusic-promoted-sparkles-web-renderer,ytmusic-mealbar-promo-renderer {display:none!important}";
  document.addEventListener("DOMContentLoaded",()=>document.head?.append(ads),{once:true});
  css.textContent = `
    .up-result, .up-result .flex-columns, .up-result .title-column {
      height:auto!important; max-height:none!important; min-height:0!important;
    }
    .up-result { padding-block:8px!important; }
    .up-result .title, .up-result .title a, .up-result .title-column yt-formatted-string {
      white-space:normal!important; display:-webkit-box!important; -webkit-line-clamp:2!important;
      -webkit-box-orient:vertical; line-height:1.3!important; max-height:2.6em!important; overflow:hidden;
    }
    .up-result .secondary-flex-columns, .up-result .secondary-flex-columns yt-formatted-string {
      white-space:normal!important; height:auto!important; max-height:none!important;
    }
    .up-count { color:#bdbdbd;font:13px -apple-system;margin-top:3px; }
    [data-up-hide] { display:none!important; }
  `;
  let filter = "all";
  function update() {
    if (!document.head) return;
    if (!css.isConnected) document.head.append(css);
    const search = location.pathname === "/search";
    if (!search) {
      filter = "all";
      document.getElementById("up-empty")?.remove();
      if (!document.querySelector(".up-result")) return;
    }
    let matched = 0;
    for (const row of document.querySelectorAll("ytmusic-responsive-list-item-renderer,ytmusic-card-shelf-renderer")) {
      const active = search && !!row.closest("ytmusic-search-page,ytmusic-section-list-renderer");
      row.classList.toggle("up-result",active);
      if (!active) { row.removeAttribute("data-up-hide"); row.querySelector(".up-count")?.remove(); continue; }
      const d = row.data;
      const runs = [...(d?.flexColumns || []).slice(1),...(d?.fixedColumns || [])]
        .flatMap(c=>(c.musicResponsiveListItemFlexColumnRenderer || c.musicResponsiveListItemFixedColumnRenderer)?.text?.runs || []);
      const detail = [...runs,...(d?.subtitle?.runs || [])].map(r=>r.text).join(" ");
      const count = detail.match(/[\d,.]+\s*[KMB]?\s*(?:views|plays)\b/i)?.[0];
      const label = row.querySelector(".secondary-flex-columns, .subtitle");
      const parent = row.querySelector(".flex-columns");
      let badge = row.querySelector(".up-count");
      if (count && parent && (!label?.innerText.includes(count) || label.scrollWidth > label.clientWidth)) {
        if (!badge) { badge=document.createElement("div"); badge.className="up-count"; parent.append(badge); }
        if (badge.textContent !== count) badge.textContent=count;
      } else badge?.remove();
      const time = detail.match(/\b(?:(\d+):)?(\d{1,2}):(\d{2})\b/);
      const seconds = time ? (+time[1]||0)*3600 + +time[2]*60 + +time[3] : null;
      const type = d?.overlay?.musicItemThumbnailOverlayRenderer?.content?.musicPlayButtonRenderer?.playNavigationEndpoint?.watchEndpoint?.watchEndpointMusicSupportedConfigs?.watchEndpointMusicConfig?.musicVideoType;
      const match = filter==="all" ||
        (filter==="music" && (["MUSIC_VIDEO_TYPE_ATV","MUSIC_VIDEO_TYPE_OMV"].includes(type) || /\bsong\b/i.test(detail))) ||
        (filter==="popular" && !!count && /(?:\d[.,\d]*\s*[MB]|\d{1,3}(?:,\d{3}){2,})\s*(?:views|plays)/i.test(count)) ||
        (seconds !== null && ((filter==="short" && seconds<240) || (filter==="medium" && seconds>=240 && seconds<=1200) || (filter==="long" && seconds>1200)));
      row.toggleAttribute("data-up-hide",!match);
      if (match) matched++;
    }
    let empty = document.getElementById("up-empty");
    if (search && filter!=="all" && !matched) {
      if (!empty) {
        empty = document.createElement("div");
        empty.id = "up-empty";
        empty.style="position:fixed;bottom:20px;left:16px;right:16px;padding:12px;background:#303030;color:white;border-radius:12px;font:15px -apple-system;z-index:2000";
        empty.textContent="No loaded results match. Try All results.";
        document.body.append(empty);
      }
    } else empty?.remove();
  }
  window.uMusicFilter = value => { filter=value; update(); };
  let scheduled = false;
  function schedule() {
    if (scheduled) return;
    scheduled = true;
    setTimeout(()=>{ scheduled=false; update(); },120);
  }
  // Inspect search rows only when the page changes, never on a playback timer.
  const changes = new MutationObserver(records=>{
    if (location.pathname!=="/search") return;
    if (records.some(r=>r.target.parentElement?.closest("ytmusic-search-page") ||
        [...r.addedNodes].some(n=>n.nodeType===1 && (n.matches("ytmusic-search-page,ytmusic-responsive-list-item-renderer,ytmusic-card-shelf-renderer") || n.querySelector("ytmusic-search-page"))))) schedule();
  });
  changes.observe(document,{subtree:true,childList:true,characterData:true});
  document.addEventListener("DOMContentLoaded",schedule,{once:true});
  document.addEventListener("yt-navigate-finish",schedule);
  window.addEventListener("resize",schedule);
  window.addEventListener("popstate",schedule);
})();
