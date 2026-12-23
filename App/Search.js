(query => {
  const page = new URL(location.href);
  const related = query === null;
  if (related ? page.pathname !== "/watch" :
      (page.pathname !== "/results" || page.searchParams.get("search_query") !== query)) return null;
  const songs = new Map();
  function add(id, title, artist, info = {}) {
    if (related && id === page.searchParams.get("v")) return;
    if (!/^[a-zA-Z0-9_-]{11}$/.test(id || "") || !title?.trim() || /^[0-9: ]+$/.test(title)) return;
    const song = songs.get(id) || {id,title:title.trim(),artist:artist?.trim() || "YouTube"};
    const metadata = text(info.publishedTimeText) || info.detail || "";
    const age = metadata.match(/(\d+)\s+(minute|hour|day|week|month|year)s? ago/i);
    if (age && song.ageDays == null) song.ageDays = Math.floor(Number(age[1])*({minute:0,hour:0,day:1,week:7,month:30,year:365})[age[2].toLowerCase()]);
    const views = (text(info.viewCountText) || text(info.shortViewCountText) || info.detail || "").match(/([0-9.,]+)\s*([KMB]?) views/i);
    if (views && song.views == null) song.views = Math.round(Number(views[1].replace(/,/g,""))*({K:1e3,M:1e6,B:1e9}[views[2].toUpperCase()] || 1));
    const duration = text(info.lengthText) || info.duration;
    if (typeof duration === "string" && /^[0-9:]+$/.test(duration)) song.lengthSeconds = duration.split(":").reduce((n,x)=>n*60+Number(x),0);
    songs.set(id,song);
  }
  const text = x => x?.simpleText || x?.runs?.map(r => r.text).join("") || x?.content;
  function collect(node) {
    if (!node || typeof node !== "object" || songs.size >= 40) return;
    if (node.adSlotRenderer || node.promotedSparklesWebRenderer) return;
    const v = node.videoRenderer || node.videoWithContextRenderer || node.compactVideoRenderer || node.compactVideoWithContextRenderer;
    if (v) return add(v.videoId,text(v.title),text(v.ownerText || v.shortBylineText || v.longBylineText),v);
    const lockup = node.lockupViewModel;
    if (lockup) {
      const m = lockup.metadata?.lockupMetadataViewModel;
      const parts = m?.metadata?.contentMetadataViewModel?.metadataRows?.flatMap(row=>row.metadataParts || []) || [];
      return add(lockup.contentId,text(m?.title),text(parts[0]?.text),{duration:lockup.contentImage?.thumbnailViewModel?.overlays?.flatMap(o=>o.thumbnailOverlayBadgeViewModel?.thumbnailBadges || []).find(b=>b.thumbnailBadgeViewModel?.text)?.thumbnailBadgeViewModel?.text,detail:parts.map(p=>text(p.text)).join(" ")});
    }
    for (const child of Object.values(node)) collect(child);
  }
  collect(window.ytInitialData?.contents);
  for (const a of document.querySelectorAll('a[href*="/watch?"]')) {
    if (a.closest('ytm-ad-slot-renderer,ytd-ad-slot-renderer')) continue;
    const row = a.closest("ytm-video-with-context-renderer,ytm-video-renderer,ytd-video-renderer,yt-lockup-view-model,ytm-compact-video-renderer") || a;
    add(new URL(a.href, location.href).searchParams.get("v"),
        row.querySelector("h3,h4,.media-item-headline,#video-title")?.textContent || a.textContent || a.getAttribute("aria-label"),
        row.querySelector(".media-item-byline, .yt-content-metadata-view-model__metadata-text, #channel-name")?.textContent,
        {detail:row.innerText || "",duration:row.querySelector(".badge-shape-wiz__text, .time-status, #time-status")?.textContent?.trim()});
  }
  return JSON.stringify([...songs.values()].slice(0,40));
})
