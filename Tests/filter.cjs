const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const rules = JSON.parse(fs.readFileSync("App/Player.swift","utf8").split('let rules = """')[1].split('"""')[0]);
const blocked = url => rules.some(r => new RegExp(r.trigger["url-filter"]).test(url));
assert(blocked("https://pubads.g.doubleclick.net/request"));
assert(!blocked("https://m.youtube.com/watch?v=example"));
assert(!blocked("https://video.googlevideo.com/videoplayback"));
let inspect, ad = false, skips = 0, status;
const video = {muted:false, paused:false};
const skip = {getClientRects:()=>[1], click:()=>skips++};
vm.runInNewContext(fs.readFileSync("App/Filter.js","utf8"), {
  location:{hostname:"m.youtube.com"},
  document:{addEventListener(){}, createElement:()=>({}),
    querySelector:s=>s.startsWith("video")?video:s.includes("skip")?skip:ad},
  MutationObserver:class {constructor(fn){inspect=fn} observe(){}},
  window:{webkit:{messageHandlers:{playback:{postMessage:s=>status=s}}}}
});
assert.equal(status,"Playing");
for (const original of [false,true]) {
  video.muted=original;
  ad=true; inspect();
  assert(video.muted);
  ad=false; inspect();
  assert.equal(video.muted,original);
}
assert.equal(skips,2);
console.log("Passed URL matching, ad mute, skip and volume restoration");
