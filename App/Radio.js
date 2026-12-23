if (location.origin !== "https://music.youtube.com" ||
    new URL(location.href).searchParams.get("v") !== seed) return null;
const tracks = [], seen = new Set([seed]);
const text = v => v?.runs?.map(r=>r.text).join("") || v?.simpleText;
for (const row of document.querySelectorAll("ytmusic-player-queue-item,ytmusic-playlist-panel-video-renderer")) {
  const d = row.data;
  const id = d?.videoId;
  const type = d?.navigationEndpoint?.watchEndpoint?.watchEndpointMusicSupportedConfigs?.watchEndpointMusicConfig?.musicVideoType;
  if (!["MUSIC_VIDEO_TYPE_ATV","MUSIC_VIDEO_TYPE_OMV"].includes(type) ||
      !/^[\w-]{11}$/.test(id || "") || seen.has(id)) continue;
  const title = text(d.title), artist = text(d.shortBylineText) || text(d.longBylineText);
  if (!title || !artist) continue;
  const duration = text(d.lengthText);
  const lengthSeconds = /^\d+:\d\d$/.test(duration || "") ? duration.split(":").reduce((n,s)=>n*60+Number(s),0) : undefined;
  tracks.push({id,title,artist,lengthSeconds});
  seen.add(id);
}
return JSON.stringify(tracks);
