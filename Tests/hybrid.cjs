const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
let click, change;
const calls = [];
const location = new URL("https://music.youtube.com/playlist?list=PLdemo");
const window = {webkit:{messageHandlers:{musicSelection:{postMessage:x=>calls.push(x)}}},addEventListener(){}};
const document = {addEventListener:(name,f)=>click=f,querySelector:()=>null};
vm.runInNewContext(fs.readFileSync("App/MusicBridge.js","utf8"),{
  location,document,window,URL,setInterval:f=>change=f,setTimeout:f=>f()
});
const row = id => ({data:{playlistItemData:{videoId:id}},querySelector:s=>
  s.startsWith(".title")?{textContent:id}:s.includes("channel")?{textContent:"Band"}:null});
const tracks = [row("abcdefghijk"),row("lmnopqrstuv")];
function tap(path,playlist=true,isTrusted=true) {
  let stopped=false;
  const target={closest:s=>s==="a[href]"?new URL(path,location):
    s.startsWith("ytmusic-responsive")?tracks[1]:
    playlist && s.startsWith("ytmusic-playlist-shelf")?{querySelectorAll:()=>tracks}:null};
  click({target,isTrusted,button:0,preventDefault(){stopped=true},stopImmediatePropagation(){}});
  return stopped;
}
assert(!tap("/playlist?list=PLmore"));
assert(!tap("/channel/artist"));
assert(!tap("/watch?v=invalid"));
assert(!tap("/watch?v=lmnopqrstuv",true,false));
assert(!tap("https://example.com/watch?v=lmnopqrstuv"));
assert(tap("/watch?v=lmnopqrstuv"));
assert.equal(calls.length,1);
assert.equal(calls[0].id,"lmnopqrstuv");
assert.equal(calls[0].tracks.length,2);
assert.equal(calls[0].tracks[1].artist,"Band");
assert(tap("/watch?v=lmnopqrstuv",false));
assert.equal(calls[1].tracks.length,1);
location.href="https://music.youtube.com/watch?v=abcdefghijk";
change();change();
assert.equal(calls.length,3);
assert.equal(calls[2].id,"abcdefghijk");
console.log("Passed playlist navigation, song selection, queue order, single picks and SPA handoff");
