const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const listeners = {}, handlers = {}, messages = [];
let prompt, resumes = 0;
const video = {
  currentTime: 30, duration: 120, paused: false,
  async play() { this.paused = false; resumes++; },
  pause() { this.paused = true; },
  webkitSupportsPresentationMode: () => true,
  webkitSetPresentationMode(mode) { this.webkitPresentationMode = mode; }
};
const document = {
  title:"Song - YouTube",
  querySelector: s => s.startsWith("video") ? video : null,
  querySelectorAll: () => [video],
  createElement: () => ({style:{},remove(){}}),
  getElementById: () => null,
  documentElement:{append:b=>prompt=b},
  addEventListener(name,fn){(listeners[name]??=[]).push(fn)}
};
const emit = name => listeners[name].forEach(fn=>fn({target:video,stopImmediatePropagation(){}}));
const window = {webkit:{messageHandlers:{playback:{postMessage:m=>messages.push(m)}}}};
vm.runInNewContext(fs.readFileSync("App/Filter.js","utf8"), {
  window,document,location:{hostname:"m.youtube.com"},
  MutationObserver:class {observe(){}},setInterval(){},setTimeout(){},
  navigator:{audioSession:{},mediaSession:{setActionHandler:(k,h)=>handlers[k]=h}}
});
(async()=>{
  emit("playing");
  assert.equal(messages.at(-1).title,"Song");
  handlers.nexttrack();
  assert.equal(messages.at(-1).step,1);
  handlers.previoustrack();
  assert.equal(messages.at(-1).step,-1);
  assert.equal(video.currentTime,30);
  await window.uControl("seek",10);
  assert.equal(video.currentTime,10);
  document.hidden=true;
  emit("visibilitychange");
  video.pause(); emit("pause");
  assert.equal(resumes,1);
  emit("visibilitychange");
  handlers.pause(); emit("pause");
  assert(video.paused);
  assert.equal(resumes,1,"explicit lock-screen pause must win");
  handlers.play();
  messages.length=0;
  emit("ended");
  assert.equal(messages.some(m=>m.step===1),true);
  console.log("Passed metadata, seeking, lock retry and remote track controls");
})();
video.currentSrc="blob:https://m.youtube.com/example";
assert.equal(window.uSource().blob,true);
video.currentSrc="https://example.googlevideo.com/video";
assert.equal(window.uSource().url,video.currentSrc);
window.ytInitialPlayerResponse={streamingData:{adaptiveFormats:[{mimeType:"audio/mp4",url:"https://example.googlevideo.com/audio"}]}};
assert.equal(window.uSource().url,"https://example.googlevideo.com/audio");
video.muted=true;
video.volume=0;
emit("playing");
assert.equal(video.muted,false);
assert.equal(video.volume,1);
const lookup = document.querySelector;
document.querySelector = s => s.includes(".ad-showing") ? {} : lookup(s);
video.muted=true;
emit("playing");
assert.equal(video.muted,true);
document.querySelector=lookup;
emit("playing");
assert.equal(video.muted,false);
assert.deepEqual([...window.uSource().urls],["https://example.googlevideo.com/audio","https://example.googlevideo.com/video"]);
console.log("Passed audio recovery, active ad mute and alternate sources");
window.ytInitialPlayerResponse=null;
video.currentSrc="blob:https://m.youtube.com/test";
video.querySelectorAll=()=>[{src:"https://example.googlevideo.com/backup"}];
window.performance={getEntriesByType:()=>[{name:"https://example.googlevideo.com/api/manifest/hls_playlist/test"}]};
assert.deepEqual([...window.uSource().urls],["https://example.googlevideo.com/backup","https://example.googlevideo.com/api/manifest/hls_playlist/test"]);
console.log("Passed source and manifest fallback for browser-managed media");
for (const fallback of [true,false]) {
  const page = {ManagedMediaSource:class {},webkit:window.webkit};
  const doc = {...document, createElement:()=>({canPlayType:()=>"probably"})};
  vm.runInNewContext(fs.readFileSync("App/Filter.js","utf8"),{
    location:{hostname:"m.youtube.com",pathname:"/watch",search:fallback?"?uplayer_web=1":""},
    document:doc,window:page,MutationObserver:class {observe(){}}
  });
  assert.equal(!!page.ManagedMediaSource,fallback);
}
console.log("Passed iPhone streaming preference and web fallback");
