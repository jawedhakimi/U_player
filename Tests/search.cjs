const assert = require("node:assert/strict");
const vm = require("node:vm");
const fs = require("node:fs");
const song = {id:"abcdefghijk",title:"Sample",artist:"Artist"};
const v = {videoRenderer:{videoId:song.id,title:{runs:[{text:song.title}]},ownerText:{simpleText:song.artist}}};
const window={ytInitialData:{contents:[v,v,{adSlotRenderer:v}]}};
const location={href:"https://www.youtube.com/results?search_query=A%2BB+music&x=1"};
const document={querySelectorAll:()=>[]};
const search=vm.runInNewContext(fs.readFileSync("App/Search.js","utf8"),{location,window,URL,document});
assert.deepEqual(JSON.parse(search("A+B music")),[song]);
assert.equal(search("previous"),null);
location.href=location.href.replace("+music","%20music");
window.ytInitialData=null;
document.querySelectorAll=()=>[{href:"/watch?list=foo&v=abcdefghijk",closest:()=>null,querySelector:()=>null,textContent:song.title}];
assert.equal(JSON.parse(search("A+B music"))[0].id,song.id);
console.log("Passed encoded search, stale results, deduplication and DOM fallback");
location.href="https://m.youtube.com/watch?v=abcdefghijk";
window.ytInitialData={contents:[v,{compactVideoRenderer:{videoId:"zyxwvutsrqp",title:{simpleText:"Related"}}}]};
assert.deepEqual(JSON.parse(search(null)).map(s=>s.id),["zyxwvutsrqp"]);
console.log("Passed related track extraction and current track exclusion");
window.ytInitialData={contents:[{videoRenderer:{
  videoId:"qwertyuiopa",title:{simpleText:"Artist Music"},
  publishedTimeText:{simpleText:"2 weeks ago"},viewCountText:{simpleText:"12,345 views"},lengthText:{simpleText:"3:05"}
}}]};
const metadata=JSON.parse(search(null))[0];
assert.equal(metadata.ageDays,14);
assert.equal(metadata.views,12345);
assert.equal(metadata.lengthSeconds,185);
console.log("Passed discovery metadata parsing");
window.ytInitialData={contents:[{videoWithContextRenderer:{videoId:song.id,title:{simpleText:"Sample"}}}]};
document.querySelectorAll=()=>[{href:"/watch?v=abcdefghijk",closest:()=>null,querySelector:()=>null,textContent:song.title,innerText:"Sample · 1.2M views · 3 days ago"}];
location.href="https://m.youtube.com/results?search_query=music";
const enriched=JSON.parse(search("music"))[0];
assert.equal(enriched.views,1200000);
assert.equal(enriched.ageDays,3);
