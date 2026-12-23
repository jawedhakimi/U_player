(query => {
  const page = new URL(location.href);
  const related = query === null;
  if (related ? page.pathname !== "/watch" :
      (page.pathname !== "/results" || page.searchParams.get("search_query") !== query)) return null;
  const songs = new Map();
  function add(id, title, artist) {
    if (related && id === page.searchParams.get("v")) return;
    if (!/^[a-zA-Z0-9_-]{11}$/.test(id || "") || songs.has(id) || !title?.trim() || /^[0-9: ]+$/.test(title)) return;
    songs.set(id,{id,title:title.trim(),artist:artist?.trim() || "YouTube"});
  }
  const text = x => x?.simpleText || x?.runs?.map(r => r.text).join("") || x?.content;
  function collect(node) {
    if (!node || typeof node !== "object" || songs.size >= 40) return;
    if (node.adSlotRenderer || node.promotedSparklesWebRenderer) return;
    const v = node.videoRenderer || node.videoWithContextRenderer || node.compactVideoRenderer || node.compactVideoWithContextRenderer;
    if (v) return add(v.videoId,text(v.title),text(v.ownerText || v.shortBylineText || v.longBylineText));
    const lockup = node.lockupViewModel;
    if (lockup) {
      const m = lockup.metadata?.lockupMetadataViewModel;
      return add(lockup.contentId,text(m?.title),text(m?.metadata?.contentMetadataViewModel?.metadataRows?.[0]?.metadataParts?.[0]?.text));
    }
    for (const child of Object.values(node)) collect(child);
  }
  collect(window.ytInitialData?.contents);
  for (const a of document.querySelectorAll('a[href*="/watch?"]')) {
    if (a.closest('ytm-ad-slot-renderer,ytd-ad-slot-renderer')) continue;
    const row = a.closest("ytm-video-with-context-renderer,ytm-video-renderer,ytd-video-renderer,yt-lockup-view-model,ytm-compact-video-renderer") || a;
    add(new URL(a.href, location.href).searchParams.get("v"),
        row.querySelector("h3,h4,.media-item-headline,#video-title")?.textContent || a.textContent || a.getAttribute("aria-label"),
        row.querySelector(".media-item-byline, .yt-content-metadata-view-model__metadata-text, #channel-name")?.textContent);
  }
  return JSON.stringify([...songs.values()].slice(0,40));
})
