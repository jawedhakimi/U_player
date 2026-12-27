const assert = require("node:assert/strict");
const source = require("node:fs").readFileSync("App/Downloads.swift","utf8");
const script = source.split('let script = """')[1].split('"""')[0];
const read = new Function("location","window","document","key",script);
const key = "abcdefghijk";
const location = new URL("https://m.youtube.com/watch?v="+key);
const file = {mimeType:"audio/mp4",url:"https://example.googlevideo.com/videoplayback"};
const data = {videoDetails:{videoId:key},playabilityStatus:{status:"OK"},streamingData:{adaptiveFormats:[file]}};
const lookup = () => read(location,{ytInitialPlayerResponse:data},{querySelector:()=>null},key);
assert.equal(lookup(),file.url);
for (const flag of ["drmFamilies","cipher","signatureCipher"]) {
  file[flag]="protected";
  assert.equal(lookup(),"unavailable");
  delete file[flag];
}
data.videoDetails.videoId="lmnopqrstuv";
assert.equal(lookup(),null);
console.log("Passed audio source validation, protected content and wrong track checks");
