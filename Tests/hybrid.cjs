const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const calls = [], events = {}, ticks = [];
const location = new URL("https://music.youtube.com/watch?v=abcdefghijk&list=PLtest");
const window = {webkit:{messageHandlers:{musicSelection:{postMessage:x=>calls.push(x)}}}};
const musicEndpoint = (videoId,type="ATV")=>({watchEndpoint:{videoId,
  watchEndpointMusicSupportedConfigs:{watchEndpointMusicConfig:{musicVideoType:"MUSIC_VIDEO_TYPE_"+type}}}});
const tracks = ["abcdefghijk","lmnopqrstuv"].map((videoId,i)=>({
  data:{videoId,navigationEndpoint:musicEndpoint(videoId),lengthText:{simpleText:i?"3:24":"3:20"},title:{simpleText:"Song"},shortBylineText:{simpleText:"Band"}},
  hasAttribute:()=>i===0
}));
tracks.push({data:{...tracks[1].data,videoId:"99999999999",navigationEndpoint:musicEndpoint("99999999999","UGC")},hasAttribute:()=>false});
const total={textContent:"0:15"};
const document={addEventListener:(name,f)=>events[name]=f,querySelector:()=>null,
  querySelectorAll:s=>s.startsWith("ytmusic-player-queue-item")?tracks:s.includes(".total-time")?[total]:[]};
vm.runInNewContext(fs.readFileSync("App/MusicBridge.js","utf8"),{
  location,document,window,URL,setInterval:f=>ticks.push(f),setTimeout:f=>f(),clearTimeout(){}
});
let minimized=0, nativeOnly=false;
document.documentElement={toggleAttribute:(key,value)=>{ if(key==="data-up-active") nativeOnly=value; }};
document.querySelector=s=>s.includes(".minimize-button")?{getClientRects:()=>[{}],click(){minimized++;}}:null;
ticks[0]();ticks[0]();
assert.equal(minimized,1);
assert.equal(nativeOnly,true);
console.log("Passed web player collapse on selection");
assert.equal(calls.length,1);
assert.equal(calls[0].tracks.length,2);
assert.equal(calls[0].tracks[1].seconds,"204");
assert.equal(calls[0].tracks[1].artist,"Band");
window.uNativeState({id:"abcdefghijk",playing:true,position:30,duration:200});
for(const [button,action] of [["#play-pause-button","toggle"],[".next-button","next"],[".previous-button","previous"]]){
  events.click({target:{closest:s=>s.split(",").includes(button)},isTrusted:true,preventDefault(){},stopImmediatePropagation(){}});
  assert.equal(calls.at(-1).action,action);
}
const slider={getBoundingClientRect:()=>({width:200,left:10})};
const touch={target:{closest:()=>slider},clientX:160,preventDefault(){},stopImmediatePropagation(){}};
events.pointerdown(touch);events.pointerup(touch);
assert.equal(calls.at(-1).value,150);
let advanced = false;
document.querySelector = s => s.endsWith(".next-button") ? {click(){advanced=true;}} : null;
window.uNativeState({id:"lmnopqrstuv",playing:true,position:0,duration:0});
assert(advanced);
assert.equal(total.textContent,"3:24");
assert.equal(location.searchParams.get("v"),"abcdefghijk");
console.log("Passed in-page Next and queue length during loading");
console.log("Passed playlist handoff, duplicate guard, playback buttons and seek");
const radio = new Function("location","document","seed",fs.readFileSync("App/Radio.js","utf8"));
function entry(videoId,type) {
  return {data:{videoId,title:{simpleText:"Title"},shortBylineText:{simpleText:"Artist"},
    lengthText:{simpleText:"3:15"},navigationEndpoint:{watchEndpoint:{
      watchEndpointMusicSupportedConfigs:{watchEndpointMusicConfig:{musicVideoType:"MUSIC_VIDEO_TYPE_"+type}}
    }}}};
}
const page = {querySelectorAll:()=>[entry("abcdefghijk","ATV"),entry("lmnopqrstuv","OMV"),
  entry("01234567890","UGC"),entry("98765432109","PODCAST_EPISODE"),entry("mnopqrstuvw","ATV"),entry("mnopqrstuvw","ATV")]};
assert.equal(radio(location,page,"lmnopqrstuv"),null);
const results=JSON.parse(radio(location,page,"abcdefghijk"));
assert.deepEqual(results.map(x=>x.id),["lmnopqrstuv","mnopqrstuvw"]);
assert.equal(results[0].lengthSeconds,195);
console.log("Passed music-only radio, stale seed, deduplication and duration checks");

// An artist shelf can still show the previous hidden queue and /watch URL.
const shelf = ["01234567890","abcdefghijk","lmnopqrstuv"].map((videoId,i)=>({
  data:{navigationEndpoint:musicEndpoint(videoId,"OMV"),playlistItemData:{videoId},flexColumns:["Title "+i,"Artist"].map(text=>({
    musicResponsiveListItemFlexColumnRenderer:{text:{runs:[{text}]}}
  }))},
  closest:()=>({querySelectorAll:()=>shelf}),hasAttribute:()=>false
}));
function tap(row,other) {
  let stopped=false;
  events.click({isTrusted:true,target:{closest:s=>s.startsWith("ytmusic-responsive-list")?row:
    s==="a[href]" && other==="artist"?{href:"https://music.youtube.com/channel/123"}:
    s.includes("#menu") && other==="menu"?{}:null},
    preventDefault(){stopped=true},stopImmediatePropagation(){}});
  return stopped;
}
const before=calls.length;
assert(tap(shelf[0]));
assert(tap(shelf[1]));
assert.equal(calls.at(-1).id,"abcdefghijk");
assert.equal(calls.at(-1).tracks[2].title,"Title 2");
assert.equal(calls.at(-1).direct,true);
advanced=false;
window.uNativeState({id:"abcdefghijk",playing:true,position:0,duration:200});
window.uNativeState({id:"lmnopqrstuv",playing:true,position:0,duration:200});
assert(!advanced,"native skips must leave the visible artist page alone");
assert.equal(calls.at(-1).tracks[1].artist,"Artist");
ticks[0]();
assert.equal(calls.length,before+2);
assert(!tap(shelf[1],"artist"));
assert(!tap(shelf[1],"menu"));
assert.equal(calls.length,before+2);
console.log("Passed rapid artist shelf selections, stale queue, neighboring tracks and navigation links");
ticks[0](); assert.equal(calls.length,before+2);
location.pathname="/";
const home={webkit:window.webkit};
let navigated=false;
vm.runInNewContext(fs.readFileSync("App/MusicBridge.js","utf8"),{
  location,window:home,URL,setInterval(){},clearTimeout(){},
  document:{addEventListener(){},querySelectorAll:()=>[],querySelector:s=>s==="ytmusic-app"?{dispatchEvent(){navigated=true}}:null}
});
home.uNativeState({id:"abcdefghijk",playing:true,position:30,duration:200});
assert(!navigated);
console.log("Passed Home navigation during playback");

shelf[1].data.navigationEndpoint=musicEndpoint("abcdefghijk","UGC");
delete shelf[2].data.navigationEndpoint;
assert(tap(shelf[0]));
assert.deepEqual(Array.from(calls.at(-1).tracks,x=>x.id),["01234567890"]);
assert(tap(shelf[1]));
assert.equal(calls.at(-1).id,"abcdefghijk");
assert.equal(calls.at(-1).tracks.length,2);
