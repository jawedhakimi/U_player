const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const code = fs.readFileSync("App/MusicBridge.js","utf8");
const handlers = {}, clicks = {};
let button, focused=false, inputs=0;
const host={style:{},querySelector:s=>s===".up-clear-search"?button:field,append:b=>button=b};
const field={value:"test",matches:()=>true,parentElement:host,closest:()=>null,style:{},
  focus(){focused=true},dispatchEvent(e){if(e.type==="input") inputs++}};
const document={createElement:()=>({style:{},setAttribute(){},addEventListener:(k,f)=>clicks[k]=f}),
  addEventListener:(k,f)=>handlers[k]=f};
vm.runInNewContext(code.slice(code.indexOf("// Keep the clear control")),{
  document,location:{origin:"https://music.youtube.com"},getComputedStyle:()=>({position:"static"}),Event
});
handlers.input({target:field});
assert.equal(button.style.display,"block");
clicks.click({preventDefault(){},stopPropagation(){}});
assert.equal(field.value,"");
assert(focused && inputs===1);
assert.equal(button.style.display,"none");
console.log("Passed clear, refocus and input dispatch");
