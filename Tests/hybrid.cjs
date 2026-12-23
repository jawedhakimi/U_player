const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const calls = [], events = {}, ticks = [];
const location = new URL("https://music.youtube.com/watch?v=abcdefghijk&list=PLtest");
const window = {webkit:{messageHandlers:{musicSelection:{postMessage:x=>calls.push(x)}}}};
const tracks = ["abcdefghijk","lmnopqrstuv"].map((videoId,i)=>({
  data:{videoId,lengthText:{simpleText:i?"3:24":"3:20"},title:{simpleText:"Song"},shortBylineText:{simpleText:"Band"}},
  hasAttribute:()=>i===0
}));
const total={textContent:"0:15"};
const document={addEventListener:(name,f)=>events[name]=f,querySelector:()=>null,
  querySelectorAll:s=>s.startsWith("ytmusic-player-queue-item")?tracks:s.includes(".total-time")?[total]:[]};
vm.runInNewContext(fs.readFileSync("App/MusicBridge.js","utf8"),{
  location,document,window,URL,setInterval:f=>ticks.push(f),setTimeout:f=>f(),clearTimeout(){}
});
ticks[0]();ticks[0]();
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
