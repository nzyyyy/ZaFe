/* Shared helpers, state, fixtures access, DOM patching and snapshot utilities. */
(() => {
'use strict';
const V = window.ZaFeViews = window.ZaFeViews || {};
const { records, ocrSource } = window.ZaFeFixtures;
const $ = id => document.getElementById(id);
const esc = value => String(value ?? '').replace(/[&<>"']/g, char => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[char]));
const icons = {
  stack:'<path d="m12 3 8.6 4.7L12 12.5 3.4 7.7 12 3Z"/><path d="m3.4 12 8.6 4.8 8.6-4.8M3.4 16.4l8.6 4.8 8.6-4.8"/>',
  columns:'<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M8 4v16m5-16v16"/>',
  desktop:'<rect x="3" y="4" width="18" height="13" rx="2"/><path d="M12 17v3m-4 0h8"/>',
  dual:'<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M10 4v16"/>',
  bolt:'<path d="m13 2-9 12h7l-1 8 10-12h-7l1-8Z"/>',
  eye:'<path d="M2 12c2.7-4 6-6 10-6s7.3 2 10 6c-2.7 4-6 6-10 6s-7.3-2-10-6Z"/><circle cx="12" cy="12" r="2.5"/>',
  menu:'<path d="M4 6h16M4 12h16M4 18h16"/>',
  drop:'<path d="M12 3v12m-4-4 4 4 4-4M4 16v4h16v-4"/>',
  crop:'<path d="M8 3H4v4m12-4h4v4M4 17v4h4m12-4v4h-4M8 8h8v8H8z"/>',
  focus:'<circle cx="12" cy="12" r="8"/><circle cx="12" cy="12" r="2.5"/>',
  pin:'<path d="m9 4 10 9-3 1-3 4-2-2-6 5 5-6-3-3 4-3z"/>',
  ocr:'<path d="M8 3H4v4m12-4h4v4M4 17v4h4m12-4v4h-4M8 9h8m-8 3h8m-8 3h5"/>',
  record:'<circle cx="12" cy="12" r="8.5"/><circle cx="12" cy="12" r="3.7" fill="currentColor" stroke="none"/>',
  play:'<path d="m8 5 12 7-12 7Z"/>',
  pause:'<path d="M9 5v14m6-14v14"/>',
  language:'<path d="M3 5h11M8 3v2m-3 2c1 4 4 7 8 9m-1-9c-1 5-4 8-8 10m10 4 3.5-9 3.5 9m-6-2h5"/>',
  settings:'<circle cx="12" cy="12" r="3.1"/><path d="m12 2 2 3 3-1 2 2-1 3 4 3-4 2 1 3-2 2-3-1-2 4-2-4-3 1-2-2 1-3-4-2 4-3-1-3 2-2 3 1z"/>',
  sliders:'<path d="M4 5h16M4 12h16M4 19h16"/><path d="M8 3v4m8 3v4m-5 3v4" stroke-width="3"/>',
  spark:'<path d="M12 2c0 7-3 10-10 10 7 0 10 3 10 10 0-7 3-10 10-10-7 0-10-3-10-10Z"/>',
  search:'<circle cx="10.5" cy="10.5" r="6"/><path d="m15 15 5 5"/>',
  note:'<path d="M16 4H5v16h11l3-3V4h-3ZM8 8h8m-8 4h8m-8 4h5"/>',
  text:'<path d="M4 6h16M4 10h16M4 14h16M4 18h11"/>',
  files:'<path d="M3 7h7l2 2h9v10H3zM3 7V5h8l2 2h7v2"/>',
  file:'<path d="M6 3h8l4 4v14H6zM14 3v5h4m-9 5h6m-6 4h6"/>',
  image:'<rect x="3" y="4" width="18" height="16" rx="2"/><circle cx="8" cy="9" r="1.3"/><path d="m4 17 5-4 3 2 4-5 5 6"/>',
  clipboard:'<rect x="5" y="5" width="14" height="16" rx="2"/><rect x="9" y="3" width="6" height="4" rx="1"/><path d="M8 12h8m-8 4h6"/>',
  star:'<path d="m12 2 3 6 7 1-5 5 1 7-6-3-6 3 1-7-5-5 7-1z"/>',
  trash:'<path d="M4 6h16M10 3h4M6 6l1 14h10l1-14M10 10v6m4-6v6"/>',
  add:'<path d="M12 5v14M5 12h14"/>',
  check:'<path d="m4 12 5 5L20 6"/>',
  copy:'<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V4H4v12h4"/>',
  close:'<path d="m6 6 12 12M18 6 6 18"/>',
  back:'<path d="m14 5-7 7 7 7"/>',
  down:'<path d="m6 9 6 6 6-6"/>',
  more:'<path d="M5 12h.01m7 0h.01m7 0h.01" stroke-width="3.5"/>',
  refresh:'<path d="M20 8a8 8 0 1 0 0 8M20 3v5h-5"/>',
  link:'<path d="M9 15l6-6m-7 7-3 1a3 3 0 0 1-4-4l3-3a3 3 0 0 1 4 0m8-2 3-1a3 3 0 0 1 4 4l-3 3a3 3 0 0 1-4 0" transform="translate(1 0) scale(.92 1)"/>',
  speaker:'<path d="M3 9h4l5-4v14l-5-4H3zm12 0a4 4 0 0 1 0 6m2-9a8 8 0 0 1 0 12"/>',
  rect:'<rect x="4" y="5" width="16" height="14" rx="1"/>',
  ellipse:'<ellipse cx="12" cy="12" rx="8" ry="6"/>',
  arrow:'<path d="m4 19 15-14m-7 0h7v7"/>',
  pen:'<path d="m6 16-2 4 5-1 11-11-3-3Z"/>',
  mouse:'<rect x="7" y="3" width="10" height="18" rx="5"/><path d="M12 6v4"/>',
  mic:'<rect x="9" y="3" width="6" height="12" rx="3"/><path d="M5 11a7 7 0 0 0 14 0m-7 7v3"/>',
  clock:'<circle cx="12" cy="12" r="8"/><path d="M12 7v5h4"/>',
  shield:'<path d="m12 3 7 3v5c0 4-2 7-7 10-5-3-7-6-7-10V6Zm-3 9 2 2 4-4"/>',
  terminal:'<rect x="3" y="4" width="18" height="16" rx="2"/><path d="m6 8 4 4-4 4m6 0h5"/>'
};
const i = name => `<svg class="ico" viewBox="0 0 24 24" aria-hidden="true">${icons[name] || icons.rect}</svg>`;
const button = (text, icon, action, value = '', classes = '', pressed, disabled = false) =>
  `<button type="button" class="${classes.includes('icon-btn') ? classes : 'btn ' + classes}" data-act="${action}" data-value="${esc(value)}" ${pressed === undefined ? '' : `aria-pressed="${pressed}"`} ${disabled ? 'disabled' : ''} ${classes.includes('icon-btn') ? `aria-label="${esc(text)}" title="${esc(text)}"` : ''}>${icon ? i(icon) : ''}${classes.includes('icon-btn') ? '' : esc(text)}</button>`;
const goButton = (text, icon, page, classes = '') => button(text, icon, 'go', page, classes);
const switchButton = (text, icon, name, value, current) => button(text, icon, name, value, 'mini-btn', current === value);
const select = (label, key, choices, value, classes='form-select') => `<select class="${classes}" aria-label="${esc(label)}" data-field="${key}">${choices.map(([id,name])=>`<option value="${esc(id)}" ${id===value?'selected':''}>${esc(name)}</option>`).join('')}</select>`;
const asPairs = choices => choices.map(item=>[item,item]);
const windowBar = (title, icon, end='') => `<div class="titlebar"><div class="traffic" aria-hidden="true"><i></i><i></i><i></i></div><h2>${icon?i(icon):''}${title}</h2><div class="space"></div>${end}</div>`;
const status = (left, right='', id='') => `<div class="status" role="status" aria-live="polite"${id?` id="${id}"`:''}>${left}<span class="space"></span>${right}</div>`;
const empty = (icon, title, body, buttons='') => `<div class="empty">${i(icon)}<strong>${title}</strong>${body?`<p>${body}</p>`:''}${buttons ? `<div class="actions">${buttons}</div>` : ''}</div>`;

const groups = [
 ['记录与取用', [
  ['library','内容库','stack','搜索、类型筛选、便签编辑和批量操作'],
  ['quick','快捷面板','bolt','列表和详情 · 方向键取用 · ⌃⌥Space'],
  ['preview','快速查看','eye','文字、图片、文件和便签附件预览'],
  ['menu','菜单栏菜单','menu','菜单栏左键打开快捷面板，右键显示此菜单'],
  ['drop','菜单栏拖放','drop','拖入示例文件，体验接收反馈']]],
 ['屏幕工具', [
  ['capture','截图与标注','crop','窗口 / 智能框选 · 标注 · ⌥1'],
  ['ball','桌面悬浮球','focus','展开快捷入口、延时截图和拖放贴图'],
  ['pins','桌面贴图','pin','图片、文字、文件、鼠标穿透 · ⌥2 / ⌥3'],
  ['ocr','OCR 文字识别','ocr','图文对照、区域选择、部分及全文复制'],
  ['record','录屏控制','record','录屏准备、暂停、继续和停止'],
  ['replay','录屏回放与导出','play','回放、裁剪范围、格式导出和收藏']]],
 ['翻译与偏好', [
  ['translate','翻译浮窗','language','输入、剪贴板、划词 · ⌥4 / ⌥5 / ⌥6'],
  ['engines','翻译引擎管理','spark','启停、排序、词典凭据及模型配置'],
  ['settings','设置','settings','通用、历史保留、捕获、翻译和外观'],
  ['annotation','标注设置','sliders','工具栏编辑、工具样式和快捷设置']]]
];
const pages = Object.fromEntries(groups.flatMap(([,items])=>items.map(([id,title,icon,hint])=>[id,{title,icon,hint}])));
const layouts = [['columns','三栏','columns'],['dual','并排','dual']];
const themes = [
 ['native','系统玻璃'],['paper','暖纸'],['graphite','石墨'],
 ['comic','漫画分镜'],['pixel','像素终端'],['geometry','几何色块'],
 ['collage','剪贴拼贴'],['blueprint','工程蓝图'],['deco','装饰艺术']
];
const filters = [['all','全部','stack'],['text','文本','text'],['image','图片','image'],['file','文件','files'],['note','便签','note'],['star','收藏','star'],['trash','最近删除','trash']];
const typeInfo = {text:['文本','text'],image:['图片','image'],file:['文件','file'],note:['便签','note']};

const state = {
 page:'library', layout:'columns', theme:'native',
 source:'all', favoritesOnly:false, filter:'all', query:'', selection:1, multi:[], quickFilter:'all', quickQuery:'', quickSelection:1, quickDetail:false, pinned:false, quickAppearance:false, reduceTransparency:false, clipboard:'ready',
 previewType:'image', previewName:'发布清单.png', previewReturn:'library', previewZoom:100, previewURL:'', previewDetail:'', context:null,
 dropActive:false, ballExpanded:false, ballCountdown:0, pinType:'image', pinScale:100, pinPass:false, pinMenu:false, pinClosed:false,
 mode:'window', tool:'', options:false, markBounds:null, area:null, markColor:'#ed706c', markThickness:3, annotationTab:'tools', hiddenTools:[],
 ocrText:ocrSource, ocrState:'ready', recordPhase:'ready', recordSeconds:0, mic:false, systemAudio:true, showClicks:false, playing:false, playSeconds:4, trimStart:0, trimEnd:23, lastExport:'',
 translationMode:'input', translationText:'Release checklist', language:'简体中文', sourceLanguage:'自动检测', translationPinned:false, englishProviders:false,
 engines:[], enginesSelected:null,
 openedEngines:['youdao'], runs:{youdao:'done'}, chosenEngine:'youdao', engineResultLayout:'stack', settingsTab:'general',
 engines:[{id:'apple',name:'Apple 翻译',tag:'A',enabled:true},{id:'youdao',name:'有道词典',tag:'有',enabled:true},{id:'deepl',name:'DeepL',tag:'D',enabled:true},{id:'model',name:'本地演示模型',tag:'AI',enabled:true,protocol:'OpenAI Chat Completions',address:'https://example.invalid/v1',model:'sample-model'}],
 preferences:{login:false,float:false,smart:true,historyDays:30,historyCount:1000,historyMegabytes:1000,hotkey:'⌃⌥Space'}, sequence:10
};

let toastTimer, countdownTimer;
let dataSource = 'fixture';
const live = { records: [], notice: null, clipboard: 'ready', copiedID: null, trashSelection: null, initialized: false,
  counts: {}, pinned: false, appearance: false, reduceTransparency: false };
function item(id){
 if(dataSource==='swift'&&live.selectedRecord?.id===id)return live.selectedRecord;
 return (dataSource==='fixture'?records:live.records).find(record=>String(record.id)===String(id));
}
function updateRecords(snapshot){
 live.ocrPending=snapshot.ocrPending||0;
 if(snapshot.selectionOnly){
  if(!live.initialized)throw new Error('No initial list snapshot');
  live.selectedRecord=snapshot.records?.[0]||null;
 }else{
  live.records=snapshot.records||[];
  live.selectedRecord=null;
 }
}
function listRecords(filter,query,quick=false) {
 const needle=query.trim().toLocaleLowerCase();
 return records.filter(record=>{
  if (filter==='trash') return record.trash && `${record.title} ${record.body}`.toLocaleLowerCase().includes(needle);
  if (record.trash) return false;
  if(!quick && state.favoritesOnly && !record.star)return false;
  if(!quick && state.source!=='all' && (state.source==='clipboard')!==['text','image'].includes(record.type))return false;
  const fits=filter==='all' || (filter==='star' && record.star) || filter===record.type;
  return fits && `${record.title} ${record.body} ${record.summary}`.toLocaleLowerCase().includes(needle);
 });
}
const libraryItems=()=>dataSource === 'fixture' ? listRecords(state.filter,state.query) : live.records;
const quickItems=()=>dataSource === 'fixture' ? listRecords(state.quickFilter,state.quickQuery,true) : live.records;
const activeRecord=()=>item(state.page==='quick'?state.quickSelection:state.selection);
const menuRow=(label,icon,action,value='',key='')=>`<button type="button" data-act="${action}" data-value="${esc(value)}">${i(icon)}<span>${esc(label)}</span>${key?`<kbd>${esc(key)}</kbd>`:''}</button>`;

const formRow=(label,control,hint='')=>`<div class="form-row"><div><strong>${label}</strong>${hint?`<small>${hint}</small>`:''}</div>${control}</div>`;
const toggleInput=(key,checked,label,disabled=false)=>`<input type="checkbox" data-field="${key}" aria-label="${esc(label)}" ${checked?'checked':''} ${disabled?'disabled':''}>`;
const numberField=(key,value,label,min=1,max=100000)=>`<input class="field" type="number" data-field="${key}" aria-label="${esc(label)}" value="${value}" min="${min}" max="${max}">`;
const sliderInput=(key,value,label,min,max)=>`<input type="range" data-field="${key}" aria-label="${esc(label)}" min="${min}" max="${max}" value="${value}">`;

function ocrProgress(query){
 return query.trim()&&live.ocrPending?' · 待识别 '+live.ocrPending+' 张':'';
}

function clipboardNotice(){
 const waiting=state.clipboard==='waiting';
 return status(`${i('shield')} ${waiting?'等待剪贴板授权':'剪贴板访问被拒绝'}`,button(waiting?'开启记录':'重试','refresh','clipboard-ready','','mini-btn')+button('系统设置','settings','permission','剪贴板访问','mini-btn'));
}

// Use the existing templates for markup. Keep live nodes when their identity stays the same.
function nodeKey(node) {
 if(node.nodeType!==Node.ELEMENT_NODE)return null;
 if(node.id)return 'id:'+node.id;
 if(node.dataset.field)return 'field:'+JSON.stringify([node.dataset.field,node.dataset.engine,node.dataset.field==='trash-check'?node.value:null]);
 const action=node.dataset.act ? node : node.matches('.rows > .actions,.engine-card')
  ? node.querySelector('.record-row,.engine-head') : null;
 if(action)return 'action:'+JSON.stringify([action.dataset.act,action.dataset.value]);
 if(node.matches('.form-row'))return 'form:'+node.querySelector('strong')?.textContent;
 return null;
}
function compatible(before,after){
 return before.nodeType===after.nodeType&&before.nodeName===after.nodeName&&before.namespaceURI===after.namespaceURI;
}
function keepDraft(node){
 if(!node)return false;
 if(node.dataset.dirty==='true')return true;
 if(node.matches('[data-field="note-body"],[data-field="note-title"]'))return Boolean(node.notePending)||(node===document.activeElement&&node.value!==node.defaultValue);
 if(node.matches('input[type="range"]'))return node.matches(':active');
 return node===document.activeElement&&node.matches('textarea,input[type="search"],input[type="text"],input[type="number"],input:not([type])');
}
function patchNode(before,after,keep){
 if(before.nodeType!==Node.ELEMENT_NODE){
  if(before.nodeValue!==after.nodeValue)before.nodeValue=after.nodeValue;
  return;
 }
 if(keep&&before.matches(keep))return;
 if(before.matches('.row-thumb')&&before.src===after.src)return;
 const draft=keepDraft(before);
 const note=before.matches('.note-sheet[data-note-text]')&&keepDraft(before.querySelector('textarea'));
 const skipAttribute=name=>name==='data-dirty'||(draft&&name==='value')||(note&&name==='data-note-text');
 for(const attr of [...before.attributes]){
  if(!skipAttribute(attr.name)&&!after.hasAttribute(attr.name))before.removeAttribute(attr.name);
 }
 for(const attr of after.attributes){
  if(!skipAttribute(attr.name)&&before.getAttribute(attr.name)!==attr.value)before.setAttribute(attr.name,attr.value);
 }
 if(before.matches('textarea')){
  if(!draft){
   if(before.defaultValue!==after.defaultValue)before.defaultValue=after.defaultValue;
   if(before.value!==after.value)before.value=after.value;
  }
  return;
 }
 if(before.matches('input')){
  if(before.type==='checkbox'||before.type==='radio'){
   if(before.checked!==after.checked)before.checked=after.checked;
  }else if(!draft&&before.value!==after.value)before.value=after.value;
  return;
 }
 patchChildren(before,after,keep);
 if(before.matches('select')&&before.value!==after.value)before.value=after.value;
}
function patchChildren(host,source,keep){
 const existing=[...host.childNodes];
 const keyed=new Map(), unkeyed=[];
 for(const node of existing){
  const key=nodeKey(node);
  if(key===null)unkeyed.push(node);
  else keyed.set(key,node);
 }
 let index=0;
 const retained=new Set();
 const nodes=[...source.childNodes].map(next=>{
  const key=nodeKey(next);
  const previous=key===null?unkeyed[index]:keyed.get(key);
  if(!previous||retained.has(previous)||!compatible(previous,next))return next;
  if(key===null)index++;
  retained.add(previous);
  patchNode(previous,next,keep);
  return previous;
 });
 for(const previous of existing)if(!retained.has(previous))previous.remove();
 let cursor=host.firstChild;
 for(const node of nodes){
  if(node===cursor)cursor=cursor.nextSibling;
  else host.insertBefore(node,cursor);
 }
}
function patchMarkup(host,markup,keep){
 const template=document.createElement('template');
 template.innerHTML=markup;
 patchChildren(host,template.content,keep);
}
function applyTheme(){
 if(document.documentElement.dataset.theme!==state.theme)document.documentElement.dataset.theme=state.theme;
}
function focusSnapshotField(name){
 if(!name)return;
 const field=document.querySelector(`[data-field="${name}"]`);
 if(field){field.focus();if(field.select)field.select();}
}

V.controls = { i, esc, button, goButton, switchButton, select, asPairs, windowBar, status, empty, formRow, toggleInput, numberField, sliderInput };
const filterGroups = [['快捷访问',['all','star']],['内容类型',['text','image','file','note']],['其他',['trash']]];
V.constants = { groups, pages, layouts, themes, filters, typeInfo, filterGroups };
V.state = state;
V.records = records;
V.live = live;
V.$ = $;
V.item = item;
V.updateRecords = updateRecords;
V.listRecords = listRecords;
V.libraryItems = libraryItems;
V.quickItems = quickItems;
V.ocrProgress = ocrProgress;
V.clipboardNotice = clipboardNotice;
V.patchMarkup = patchMarkup;
V.patchNode = patchNode;
V.applyTheme = applyTheme;
V.focusSnapshotField = focusSnapshotField;
V.isLiveSource = () => dataSource === 'swift';
V.activateLiveSource = () => { dataSource = 'swift'; };
V.setState = patch => { Object.assign(state, patch); };
V.setRecords = next => { records.length = 0; records.push(...next); };
V.setDataSource = mode => { dataSource = mode; if (mode === 'swift') live.initialized = false; };
})();
