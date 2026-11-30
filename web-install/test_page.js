'use strict';
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const source=fs.readFileSync(__dirname+'/app.js','utf8');
async function check(fail) {
  let handler,copied,selected=false;
  const elements={command:{},copy:{addEventListener:(e,h)=>handler=h},feedback:{}};
  vm.runInNewContext(source,{
    URL,location:{href:'https://stage.example/installation/'},
    document:{getElementById:id=>elements[id],createRange:()=>({selectNodeContents:()=>{selected=true;}})},
    navigator:{clipboard:{writeText:async s=>{if(fail)throw Error('denied');copied=s;}}},
    window:{getSelection:()=>({removeAllRanges(){},addRange(){}})}
  });
  await handler();
  const text=elements.command.textContent;
  assert(text.includes('https://stage.example/installation/install.sh'));
  assert(text.includes('mktemp')); assert(text.includes('--prepare'));
  assert(!text.includes('/tmp/mirsa-install.sh'));
  assert(!text.includes('password'));
  if(fail){assert(selected);assert(elements.feedback.textContent.includes('انسخه'));}
  else assert.equal(copied,text);
}
Promise.all([check(false),check(true)]).then(()=>console.log('Copy success, fallback, HTTPS relative base, private temporary script checks passed.'));
