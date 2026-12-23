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
