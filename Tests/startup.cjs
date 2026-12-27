const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
let clock;
const listeners = {}, messages = [];
const emit = name => listeners[name].forEach(fn=>fn({target:v}));
const v = {
  tagName:"VIDEO",currentTime:0,volume:1,muted:false,paused:true,duration:300,
  async play(){this.paused=false;emit("play");emit("playing")},
  pause(){this.paused=true;emit("pause")}
};
const document={
  title:"Test",
  querySelector:s=>s.startsWith("video")?v:null,
  querySelectorAll:()=>[v],
  createElement:()=>({canPlayType:()=>"probably"}),
  addEventListener(name,fn){(listeners[name]??=[]).push(fn)}
};
const window={webkit:{messageHandlers:{playback:{postMessage:m=>messages.push(m)}}}};
vm.runInNewContext(fs.readFileSync("App/Filter.js","utf8"),{
  location:{hostname:"m.youtube.com",pathname:"/watch",search:"?v=abcdefghijk"},
  window,document,navigator:{mediaSession:{setPositionState:state=>clock=state}},MutationObserver:class {observe(){}},setInterval(){}
});
(async()=>{
  emit("loadstart");
  assert(!messages.some(m=>m.sourceReady));
  v.currentSrc="https://example.googlevideo.com/audio";
  emit("loadstart");
  emit("canplay");
  assert.equal(messages.filter(m=>m.sourceReady).length,1);
  await v.play();
  assert(v.muted);
  v.currentTime=1.5;
  emit("playing");
  assert.equal(messages.at(-1).position,0);
  assert.equal(messages.at(-1).playing,false);
  window.uTransfer(null,false);
  assert(v.paused && v.muted);
  await v.play();
  assert(v.paused && v.muted);
  await window.uRelease(0,true);
  assert(v.paused);
  window.uOwner="preparing";
  await window.uRelease(0,true);
  assert(!v.muted && !v.paused);
  assert.equal(v.currentTime,0);
  await window.uControl("seek",150);
  assert.equal(v.currentTime,150);
  emit("playing");
  assert.equal(clock.position,150);
  assert.equal(clock.duration,300);
  window.uAd=()=>true;
  v.currentTime=5;
  v.paused=true;
  await window.uRelease(0,true);
  assert.equal(v.currentTime,5);
  assert(!v.paused);
  assert.equal(messages.at(-1).position,0);
  assert.equal(messages.at(-1).duration,0);
  assert.equal(clock.position,150);
  v.paused=true;
  v.play=async()=>{throw Error("Unavailable")};
  assert.equal(await window.uControl("play"),false);
  assert(!messages.some(m=>m.error));
  console.log("Passed failed web control without a modal error");
  console.log("Passed ad-to-song timing isolation and media session clock");
  console.log("Passed silent preparation, native handoff, fallback and 2:30 web seek");
})().catch(err=>{console.error(err);process.exitCode=1});
