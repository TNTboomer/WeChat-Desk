const {test}=require('node:test'), assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const html=fs.readFileSync(path.join(__dirname,'../Resources/ArchiveView.html'),'utf8');
const code=html.split('<script>')[1].split('</script>')[0];
const ctx=vm.createContext({});
vm.runInContext(code.split('// View')[0],ctx);
const {parseData,selectRows,encodeRows}=ctx;
const row={source:'test',account:'A',group:'同名',group_ref:'aa',time:'2026-06-15T16:30:00Z',text:'内容,\n"字符串"',server_id:'9223372036854775807'};
const read=a=>parseData(JSON.stringify(a),'json');
test('long ids, UTF-8 and multiline CSV',()=>{
 const csv=encodeRows(read([row]).rows,'csv');
 const after=parseData(csv,'csv').rows[0].data;
 assert.equal(after.text,row.text);assert.equal(after.server_id,row.server_id);
});
test('CSV v0.2.2',()=>{
 const original='消息序号,导出账号名称,导出账号内部标识,会话名称,会话内部标识,ISO8601时间,发送者,类型,内容,服务端消息ID\r\n1,示例,A,小组,T,2026-04-20T23:51:00+08:00,匿名,文本,你好,1234\r\n';
 assert.equal(parseData(original,'csv').rows[0].data.text,'你好');
});
test('JSONL round trip',()=>assert.equal(parseData(encodeRows(read([row]).rows,'jsonl'),'jsonl').rows[0].data.text,row.text));
test('source isolation',()=>{
 assert.throws(()=>read([row,{...row,source:'other'}]),/多个来源/);
 assert.throws(()=>read([row,{...row,account:'B'}]),/多个来源/);
});
test('same group name, different references',()=>{
 const d=read([row,{...row,group_ref:'bb'}]);assert.equal(d.labels.size,2);
 assert.equal(selectRows(d.rows,d.rows[0].key,'','','').length,1);
});
test('deduplication and conflicts',()=>{
 assert.equal(read([row,row]).duplicates,1);
 assert.throws(()=>read([row,{...row,text:'X'}]),/冲突/);
});
test('time zone, keyword and empty search',()=>{
 const r=read([row]).rows;
 assert.equal(selectRows(r,'','内容','2026-06-16','2026-06-16').length,1);
 assert.equal(selectRows(r,'','','','2026-06-15').length,0);
 assert.equal(selectRows(r,'','missing','','').length,0);
});
test('invalid input',()=>{
 assert.throws(()=>read([{...row,time:'2026-02-29T00:00:00Z'}]));
 assert.throws(()=>parseData('a\n"broken','csv'));
 assert.throws(()=>read([{...row,server_id:9007199254740992}]));
});
test('spreadsheet syntax in plain text',()=>{
 const r=read([{...row,text:'=2+2'}]).rows;
 assert.ok(encodeRows(r,'csv').includes("'=2+2"));
 assert.equal(JSON.parse(encodeRows(r,'jsonl')).text,'=2+2');
});
test('stale reads, rejected files and closing remove previous rows',async()=>{
 const nodes=new Map();
 const elem=()=>({classList:{remove(){},add(){}},value:'',textContent:'',children:[],
   append(...kids){this.children.push(...kids)},add(k){this.append(k)},replaceChildren(){this.children=[];this.textContent=''}});
 const get=id=>{if(!nodes.has(id))nodes.set(id,elem());return nodes.get(id)};
 const c=vm.createContext({document:{getElementById:get,createElement:elem},window:{addEventListener(){}},TextDecoder,Option:function(){}});
 vm.runInContext(code,c);
 let release;
 const late=c.readFile([{name:'old.jsonl',arrayBuffer:()=>new Promise(resolve=>{release=resolve})}]);
 const f={name:'new.jsonl',arrayBuffer:async()=>Buffer.from(JSON.stringify(row))};
 await c.readFile([f]);release(Buffer.from(JSON.stringify({...row,source:'old'})));await late;
 assert.equal(get('source').textContent,'test');
 await c.readFile([{...f,arrayBuffer:async()=>Buffer.from('invalid')}]);
 assert.equal(get('source').textContent,'');assert.equal(get('items').children.length,0);
 assert.equal(get('jsonl').disabled,true);
 await c.readFile([f]);c.closeFile();assert.equal(get('items').children.length,0);
});
