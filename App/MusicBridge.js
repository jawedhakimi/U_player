(() => {
  if (location.origin !== "https://music.youtube.com") return;
  const rowSelector = "ytmusic-responsive-list-item-renderer,ytmusic-two-row-item-renderer,ytmusic-player-queue-item,ytmusic-playlist-panel-video-renderer,ytmusic-card-shelf-renderer";
  const valid = id => typeof id === "string" && /^[A-Za-z0-9_-]{11}$/.test(id);
  const text = node => node?.textContent?.trim() || "";
  function watch(link) {
    if (!link?.href) return null;
    const url = new URL(link.href, location.href);
    const id = url.searchParams.get("v");
    return url.origin === location.origin && url.pathname === "/watch" && valid(id) ? id : null;
  }
  function song(row, id) {
    const data = row?.data;
    const title = row?.querySelector(".title, #title, .ytmusic-responsive-list-item-renderer.title-column, a[href*='/watch?']");
    id ||= watch(row?.querySelector("a[href*='/watch?']")) || data?.playlistItemData?.videoId ||
      data?.navigationEndpoint?.watchEndpoint?.videoId || data?.videoId;
    if (!valid(id)) return null;
    const runs = data?.flexColumns?.[1]?.musicResponsiveListItemFlexColumnRenderer?.text?.runs || data?.subtitle?.runs || [];
    const byline = runs.find(r => r.navigationEndpoint?.browseEndpoint?.browseId?.startsWith("UC"))?.text ||
      runs.find(r => r.text?.trim() && !/^(song|video|single|album|•|·)$/i.test(r.text.trim()))?.text;
    const artist = row?.querySelector("a[href*='/channel/'],a[href*='/browse/UC'], .byline, .subtitle, #byline");
    return {id, title:(text(title) || data?.title?.runs?.[0]?.text || "YouTube Music").slice(0,300),
      artist:(byline || data?.shortBylineText?.runs?.[0]?.text || text(artist) || "YouTube Music").slice(0,180)};
  }
  function send(item, playlist) {
    if (!item) return;
    let tracks = [item];
    if (playlist) {
      const rows = [...playlist.querySelectorAll(rowSelector)].map(row => song(row)).filter(Boolean);
      const index = rows.findIndex(s => s.id === item.id);
      if (index >= 0) {
        const start = index < 500 ? 0 : index;
        tracks = rows.slice(start,start+500);
      }
    }
    window.webkit.messageHandlers.musicSelection.postMessage({id:item.id,tracks});
  }
  let previous = location.href;
  document.addEventListener("click", event => {
    if (!event.isTrusted || event.button !== 0 || event.metaKey || event.ctrlKey) return;
    const target = event.target;
    if (target.closest("ytmusic-menu-renderer,ytmusic-menu-popup-renderer,ytmusic-like-button-renderer,ytmusic-toggle-button-renderer,input")) return;
    const link = target.closest("a[href]");
    const id = watch(link);
    if (link && !id) return;
    const row = target.closest(rowSelector);
    const play = target.closest("ytmusic-play-button-renderer,ytmusic-thumbnail-overlay-renderer,.play-button");
    if (!id && !play && (!row || target.closest("button,[role=button]"))) return;
    const playlist = target.closest("ytmusic-playlist-shelf-renderer,ytmusic-player-queue");
    const shelf = playlist || (location.pathname === "/playlist" || location.pathname.startsWith("/browse/MPRE") ?
      target.closest("ytmusic-shelf-renderer") : null);
    let item = song(row || link, id);
    if (!item && play && !row) {
      const list = document.querySelector("ytmusic-playlist-shelf-renderer");
      const first = list?.querySelector(rowSelector);
      if (first) { item = song(first); if (item) { event.preventDefault(); event.stopImmediatePropagation(); send(item,list); return; } }
    }
    if (!item) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    send(item,shelf);
  },true);
  // Some Music controls update history without an anchor.
  function changed() {
    if (previous === location.href) return;
    previous = location.href;
    const id = watch(location);
    if (!id) return;
    setTimeout(() => {
      if (watch(location) !== id) return;
      const queue = document.querySelector("ytmusic-player-queue");
      const row = [...(queue?.querySelectorAll(rowSelector) || [])].find(r => song(r)?.id === id);
      send(song(row || document.querySelector("ytmusic-player-bar"),id),queue);
    },350);
  }
  window.addEventListener("yt-navigate-finish",changed);
  setInterval(changed,500);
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
  setInterval(update,650);
})();
