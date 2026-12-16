/* Extracted from ZaFe-交互设计稿.html (SHA-256 b62b6897ec4bab27902cfb01702674f413d2e3333c010ab9b7295e8b2880b2d4). */
/* Only the helper and library renderers are included; studio wiring stays in the reference. */
(() => {
'use strict';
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
const records = [
 {id:1,type:'note',title:'周五发布检查',summary:'桌面工具 · 发布准备',when:'09:41',star:true,attachment:true,body:'发布前先走一遍日常操作。\n\n☑ 检查菜单栏快捷面板与系统权限\n☑ 验证截图、OCR 与录屏导出\n☐ 核对浅色、深色下的焦点和提示\n☐ 更新发布记录，整理最终构建'},
 {id:2,type:'image',title:'发布清单 · 截图',summary:'1,440 × 900 · PNG',when:'09:38',body:'发布检查台'},
 {id:3,type:'text',title:'Release checklist',summary:'剪贴板文本 · 132 字符',when:'09:31',body:'Release checklist\nReview the Quick Panel and system permissions.\nVerify screen capture, OCR, and video export.\nUpdate the release notes.'},
 {id:4,type:'file',title:'ZaFe-Release-Notes.pdf',summary:'PDF 文档 · 238 KB',when:'09:20',star:true,body:'~/Documents/ZaFe/ZaFe-Release-Notes.pdf'},
 {id:5,type:'note',title:'快捷键备忘',summary:'⌥1 截图 · ⌥4 输入翻译',when:'08:54',body:'⌃⌥Space　快捷面板\n⌥1　开始截图\n⌥2　剪贴板贴图\n⌥3　恢复最近关闭的贴图\n⌥4　输入翻译\n⌥5　剪贴板翻译\n⌥6　划词翻译'},
 {id:6,type:'file',title:'录屏素材',summary:'文件夹 · 本机引用',when:'昨天',body:'~/Movies/ZaFe/录屏素材'},
 {id:7,type:'text',title:'翻译测试样例',summary:'Keep the clipboard available.',when:'昨天',body:'Keep the clipboard available after the panel closes.'},
 {id:8,type:'note',title:'旧版菜单草稿',summary:'便签 · 今天移除',when:'今天',trash:true,retainUntil:'12 月 19 日',body:'待对照旧版菜单分组。'},
 {id:9,type:'file',title:'界面草稿-v1.pdf',summary:'文件引用 · 昨天移除',when:'昨天',trash:true,retainUntil:'12 月 18 日',body:'~/Documents/ZaFe/界面草稿-v1.pdf'}
];
const sample = () => `<div class="sample" role="img" aria-label="模拟截图，英文发布清单中列出面板权限、屏幕捕获和更新说明"><div class="sample-top"><i></i><b>Release desk</b><span class="space"></span><span class="mono">ZAFE / RELEASE</span></div><div class="sample-grid"><div><p class="mono">FRIDAY · PRE-FLIGHT</p><h4>Release<br>checklist.</h4><p>Review the Quick Panel and system permissions.</p><p>Verify screen capture, OCR, and video export.</p></div><div class="sample-stack"><b>Before shipping</b><div>✓ Panel & permissions</div><div>✓ Capture & OCR</div><div>□ Update release notes</div></div></div></div>`;
const ocrSource='Release checklist\nReview the Quick Panel and system permissions.\nVerify screen capture, OCR, and video export.\nUpdate the release notes.';
const readPreference=(key,choices,fallback)=>{
  try { const value=localStorage.getItem(key); return choices.some(([id])=>id===value)?value:fallback; } catch { return fallback; }
};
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
const pageStyleLinks = [
 ["固定侧边栏", "https://www.stylekit.top/en/styles/sidebar-fixed"],
 ["Notion 风格", "https://www.stylekit.top/en/styles/notion-style"],
 ["macOS 毛玻璃", "https://www.stylekit.top/zh/styles/macos-vibrancy"],
 ["Linear 风格", "https://www.stylekit.top/en/styles/linear-style"],
 ["漫画", "https://www.stylekit.top/en/styles/comic-style"],
 ["像素", "https://www.stylekit.top/en/styles/pixel-art"],
 ["几何", "https://www.stylekit.top/en/styles/geometric-bold"],
 ["拼贴", "https://www.stylekit.top/en/styles/collage-art"],
 ["蓝图", "https://www.stylekit.top/en/styles/blueprint"],
 ["装饰艺术", "https://www.stylekit.top/en/styles/art-deco"]
].map(([name,url])=>`<a href="${url}" target="_blank" rel="noopener">${name}</a>`).join(" · ");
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
const filterGroups = [['快捷访问',['all','star']],['内容类型',['text','image','file','note']],['其他',['trash']]];
const mainLabel = id => ({all:'全部记录',star:'我的收藏'})[id] || filters.find(f=>f[0]===id)[1];
const searchHint = id => ({all:'搜索全部记录',file:'搜索文件名或路径',image:'搜索图片名称、大小或图中文字',star:'搜索收藏'})[id] || '搜索'+mainLabel(id);
const filterDropdown = () => `<select class="form-select" aria-label="分类" data-field="filter">${filterGroups.map(([group,ids])=>`<optgroup label="${group}">${ids.map(id=>`<option value="${id}" ${state.filter===id?'selected':''}>${mainLabel(id)}</option>`).join('')}</optgroup>`).join('')}</select>`;
function libraryRail(){
 return filterGroups.map(([group,ids])=>`<div class="nav-group">${group==='其他'?'':`<div class="section-label">${group}</div>`}${ids.map(id=>{
  const count=dataSource==='swift'?(live.counts[id]||0):listRecords(id,state.query).length;
  return `<button aria-pressed="${state.filter===id}" data-act="filter" data-value="${id}">${i(filters.find(f=>f[0]===id)[2])}${mainLabel(id)}<span class="nav-count">${count}</span></button>`;
 }).join('')}</div>`).join('');
}
const sources=[['all','全部来源'],['clipboard','剪贴板'],['manual','手动添加或创建']];
function filterTools(){
 if(state.filter==='trash')return '';
 return `<button type="button" class="icon-btn" aria-label="筛选" title="筛选" popovertarget="scope-menu">${i('sliders')}</button>
 <div id="scope-menu" popover>
 <label>来源 ${select('来源','source',sources,state.source)}</label>
 <label><input type="checkbox" data-field="favoritesOnly" ${state.favoritesOnly?'checked':''}> 仅显示收藏</label>
 <div class="actions">${button('重置','','scope','reset','mini-btn')}${button('完成','','scope','apply','mini-btn primary')}</div></div>`;
}
function scopeTags(){
 const source=state.source!=='all', starred=state.favoritesOnly;
 if(!source&&!starred)return '';
 return `<div class="scope-tags">${source?button(sources.find(s=>s[0]===state.source)[1],'close','scope','source','mini-btn'):''}
 ${starred?button('仅收藏','close','scope','star','mini-btn'):''}${source&&starred?button('清除筛选','','scope','reset','mini-btn ghost'):''}</div>`;
}
function readOptions(action){
 const reset=action==='reset'||action==='global';
 const source=action==='apply'?document.querySelector('[data-field="source"]').value:state.source;
 const favoritesOnly=action==='apply'?document.querySelector('[data-field="favoritesOnly"]').checked:state.favoritesOnly;
 document.getElementById('scope-menu')?.hidePopover();
 return {source:reset||action==='source'?'all':source,favoritesOnly:!reset&&action!=='star'&&favoritesOnly};
}
document.addEventListener('beforetoggle',event=>{
 if(event.target.id!=='scope-menu'||event.newState!=='open')return;
 event.target.querySelector('select').value=state.source;
 event.target.querySelector('input').checked=state.favoritesOnly;
 const anchor=event.target.previousElementSibling.getBoundingClientRect();
 event.target.style.top=anchor.bottom+5+'px';
 event.target.style.left=Math.max(6,anchor.right-212)+'px';
},true);
function quickCount(){
 return state.quickDetail?'':`<span class="quick-count">${state.quickQuery.trim()?'找到 ':''}${quickItems().length} 项${ocrProgress(state.quickQuery)}</span>`;
}
function searchBar(quick){
 const query=quick?state.quickQuery:state.query;
 const hint=searchHint(quick?state.quickFilter:state.filter);
 return `<label class="search">${i('search')}<input spellcheck="false" aria-label="${hint}" placeholder="${hint}" type="search" data-field="${quick?'quickQuery':'query'}" value="${esc(query)}"></label>
 ${quick?'':filterDropdown()+filterTools()}`;
}
function quickTabs(){
 return `<div class="quick-filter">${filters.filter(([id])=>id!=='trash').map(([id,label])=>`<button data-act="quick-filter" data-value="${id}" aria-pressed="${state.quickFilter===id}">${id==='star'?i('star'):''}${label}</button>`).join('')}</div>`;
}

const formRow=(label,control,hint='')=>`<div class="form-row"><div><strong>${label}</strong>${hint?`<small>${hint}</small>`:''}</div>${control}</div>`;
const toggleInput=(key,checked,label,disabled=false)=>`<input type="checkbox" data-field="${key}" aria-label="${esc(label)}" ${checked?'checked':''} ${disabled?'disabled':''}>`;
const numberField=(key,value,label,min=1,max=100000)=>`<input class="field" type="number" data-field="${key}" aria-label="${esc(label)}" value="${value}" min="${min}" max="${max}">`;
const sliderInput=(key,value,label,min,max)=>`<input type="range" data-field="${key}" aria-label="${esc(label)}" min="${min}" max="${max}" value="${value}">`;
const clipboardIndicator = () => state.clipboard==='ready'
 ? '<span class="status-light" role="img" aria-label="剪贴板记录中" title="剪贴板记录中"></span>' : '';
const libraryTools = () => `
 <span id="clipboard-indicator" style="display:contents">${clipboardIndicator()}</span>
 ${goButton('快捷面板','bolt','quick','icon-btn')}
 ${button('添加文件','add','add-file','','icon-btn')}${button('新建便签','note','new-note','','icon-btn')}
 ${button('外观与布局','sliders','appearance','','icon-btn')}
 ${goButton('设置','settings','settings','icon-btn')}`;
document.addEventListener('load',event=>{
 if(event.target.classList?.contains('row-thumb'))event.target.classList.add('loaded');
},true);
function ocrProgress(query){
 return query.trim()&&live.ocrPending?' · 待识别 '+live.ocrPending+' 张':'';
}
function imageSummary(record){
 const hit=record.ocrHit;
 return hit?`图中文字 · ${esc(hit.before)}<mark>${esc(hit.match)}</mark>${esc(hit.after)}`:esc(record.summary);
}
function renderRow(record,active,quick=false,multi=!quick&&state.multi.includes(record.id)) {
 const selected=record.id===active||multi;
 const copied=quick&&live.copiedID===record.id;
 const copyLabel=copied?'已复制':record.type==='note'?'复制正文':'复制';
 const icon=typeInfo[record.type][1], isTrash=!quick && state.filter==='trash';
 return `<div class="actions" style="gap:1px;flex-wrap:nowrap">${isTrash?`<input type="checkbox" aria-label="勾选 ${esc(record.title)}" data-field="trash-check" value="${record.id}" ${multi?'checked':''}>`:''}
 <button type="button" class="record-row" data-kind="${record.type}" ${quick?'':`aria-pressed="${selected}" data-multi="${multi}"`} data-act="${quick?'quick-record':'record'}" data-value="${record.id}" ${quick?'':`data-record="${record.id}"`} ${dataSource === 'swift' ? 'draggable="true"' : ''}>
 <span class="type-mark">${i(icon)}${record.imageURL?`<img class="row-thumb" loading="lazy" draggable="false" alt="" src="zafe-resource://thumbnail/${esc(record.id)}">`:''}</span><span class="row-copy"><strong class="ellipsis">${esc(record.title)}</strong><span class="row-summary ellipsis">${imageSummary(record)}</span></span>
 ${record.star?'<span class="fav" aria-label="已收藏">★</span>':''}<time>${esc(record.when)}</time></button>${quick?`
 <button type="button" class="quick-copy" data-act="quick-copy" data-value="${esc(record.id)}" aria-label="${copyLabel}" title="${copyLabel}" aria-keyshortcuts="Meta+C">${i(copied?'check':'copy')}</button>`:''}</div>`;
}
function listTitle(quick,filter,items){
 if(quick)return '';
 const label=mainLabel(filter);
 return `<div class="list-title"><strong>${label}</strong><span>${items.length} 项${ocrProgress(state.query)}</span><span class="space"></span>
 ${!quick&&filter==='trash'&&items.length?`<label><input type="checkbox" data-field="trash-all" ${items.every(record=>state.multi.includes(record.id))?'checked':''}>全选</label>`:''}</div>`;
}
function emptyRows(quick,query,filter){
 const scoped=!quick&&(state.source!=='all'||state.favoritesOnly);
 if(query&&(filter!=='all'||scoped))return empty('search','无匹配记录','',button('在全部记录中搜索','search',quick?'quick-filter':'scope',quick?'all':'global')+button('清除搜索','close','clear-search'));
 if(scoped)return empty('stack','没有符合筛选条件的记录','',button('清除筛选','close','scope','reset'));
 if(!query&&filter==='image'&&dataSource==='swift')return empty('image','暂无图片','复制图片后可在本机识别图中文字。',button('图片文字搜索设置','ocr','ocr-settings'));
 const next=filter==='note'?button('新建便签','note','new-note'):filter==='file'?button('添加文件','add','add-file'):button('查看全部','stack',quick?'quick-filter':'filter','all');
 const emptyBody=!query && filter==='all'?'添加文件、复制内容或新建便签。':'';
 return empty(query?'search':'stack',query?'无匹配记录':filter==='trash'?'最近删除为空':'暂无记录',emptyBody,query?button('清除搜索','close','clear-search'):filter==='trash'||filter==='all'?'':next);
}
function listBody(quick=false,includeRows=true){
 const filter=quick?state.quickFilter:state.filter, query=quick?state.quickQuery:state.query;
 const items=quick?quickItems():libraryItems();
 const selection=quick?state.quickSelection:state.selection;
 return `${listTitle(quick,filter,items)}
 <div class="rows">${includeRows?(items.length?items.map(record=>renderRow(record,selection,quick)).join(''):emptyRows(quick,query,filter)):''}</div>`;
}
function libraryList(quick=false,includeRows=true) {
 return `<section class="rec-list"><div class="searchbar">${searchBar(quick)}</div>
 ${quick?quickTabs():'<div id="scope-tags">'+scopeTags()+'</div>'}
 <div id="records-content" style="display:contents">${listBody(quick,includeRows)}</div>${quick&&state.clipboard!=='ready'?clipboardNotice():''}</section>`;
}
function fitImageHits(){
 const layer=document.querySelector('.ocr-layer');
 const img=layer?.previousElementSibling;
 if(!img?.naturalWidth)return;
 const scale=Math.min(img.clientWidth/img.naturalWidth,img.clientHeight/img.naturalHeight);
 layer.style.width=img.naturalWidth*scale+'px';
 layer.style.height=img.naturalHeight*scale+'px';
}
window.addEventListener('resize',fitImageHits);
document.addEventListener('load',event=>{
 if(event.target.matches?.('.record-image img'))fitImageHits();
},true);
function indexedImage(record){
 const hit=record.ocrHit;
 const boxes=(hit?.boxes||[]).map(([[x,y],[w,h]])=>
  `<span style="left:${x*100}%;top:${y*100}%;width:${w*100}%;height:${h*100}%"></span>`).join('');
 const image=`<div class="record-image"><img src="${esc(record.imageURL)}" alt="${esc(record.title)}">${boxes?'<div class="ocr-layer" aria-hidden="true">'+boxes+'</div>':''}</div>`;
 let controls='';
 if(hit?.count>1)controls=button('上一处','back','ocr-prev',record.id,'icon-btn')+
  `<span aria-live="polite">${hit.index+1} / ${hit.count}</span>`+button('下一处','back','ocr-next',record.id,'icon-btn');
 if(!record.trash){
  if(hit)controls+=button('复制匹配行','copy','ocr-copy',record.id,'mini-btn');
  if(record.ocrState==='ready')controls+=button('查看识别文字','ocr','ocr-view',record.id,'mini-btn');
  else{
   if(record.ocrState)controls+=({empty:'未识别到文字',missing:'找不到原图'})[record.ocrState]||'识别失败';
   controls+=button(record.ocrState?'重新识别':'识别文字并加入搜索','ocr','index-image',record.id,'mini-btn');
  }
 }
 return image+(controls?`<div class="actions ocr-controls">${controls}</div>`:'');
}
function detail(record,quick=false) {
 if (!record) return `<div class="detail">${empty('dual','选择一条记录','')}</div>`;
 const liveMode = dataSource === 'swift';
 const [title,icon]=typeInfo[record.type]||['记录','rect'];
 const copied = liveMode && String(live.copiedID) === String(record.id);
 const actions=record.trash?button('恢复','refresh','restore',record.id)+button('彻底删除','trash','delete',record.id,'danger'):
 button(record.star?'取消收藏':'收藏','star','star',record.id,'icon-btn',Boolean(record.star))+
 (record.type==='note'?button('放到桌面','desktop','desktop-note',record.id,'icon-btn')+button('插入附件','image','attach',record.id,'icon-btn'):
   button('快速查看','eye','open-preview',record.id,'icon-btn')+button(copied?'已复制':'复制',copied?'check':'copy','copy',record.id,'icon-btn'))+
 (record.type==='text'?button('转为便签','note','convert',record.id,'icon-btn'):'')+
 (record.type==='image'?button('图片另存为','drop','save-image',record.id,'icon-btn'):'')+
 button('删除','trash','delete',record.id,'icon-btn danger');
 const editableNote = record.type==='note' && !record.trash && (!liveMode || Boolean(record.note && record.note.editable));
 const noteTitle = record.rawTitle !== undefined && record.rawTitle !== null ? record.rawTitle : record.title;
 const titleMarkup=editableNote
  ? `<h3><input class="note-title" aria-label="便签标题" placeholder="标题" data-field="note-title" value="${esc(noteTitle)}"></h3>`
  : (noteTitle ? `<h3>${esc(noteTitle)}</h3>` : '');
 let content;
 if (record.type==='note') {
  const body=esc(record.body);
  if (liveMode && !editableNote && !record.trash) {
   const blocks=(record.note && record.note.blocks)||[];
   const rendered=blocks.length
    ? blocks.map(block => block.type==='image'
        ? `<figure class="note-image-block"><img class="note-inline-image" src="${esc(block.url)}" alt="${esc(block.name||'')}" loading="lazy"><figcaption>${esc(block.name||'')}</figcaption></figure>`
        : `<div class="note-text-block">${esc(block.text||'')}</div>`).join('')
    : `<div class="note-text-block">${body}</div>`;
   content=`<div class="note-sheet note-readonly">${rendered}</div><div class="actions" style="margin-top:12px">${button('编辑便签','note','open-native-note',record.id)}</div>`;
  } else {
   const editor=`<textarea class="note-edit" spellcheck="false" aria-label="便签正文" data-field="note-body" ${editableNote?'':'readonly'}>\n${body}</textarea>`;
   content=record.trash?`<p>${body}</p>`:`<div class="note-sheet" data-note-text="${body}">${editor}</div>`;
   if (record.attachment) {
    content+=`<button class="attach" data-act="attachment" data-value="${record.id}"><span class="type-mark">${i('image')}</span><span><b>发布清单.png</b><small>图片附件</small></span></button>`;
   }
  }
 }
 else if(record.type==='image') {
  content=liveMode && record.imageURL
   ? indexedImage(record)
   : `<div style="margin-top:13px">${sample()}</div>`;
 }
 else if(record.type==='file') {
  if (liveMode && record.references && record.references.length) {
   content=record.references.map(ref => `<div class="attach"><span class="type-mark">${i(ref.isDirectory?'files':'file')}</span><div><b>${esc(ref.name)}</b><small>${esc(ref.isDirectory?'文件夹':'文件')}${ref.available?'':' · 引用不可用'}</small></div></div><div class="file-path">${esc(ref.path)}</div>`).join('');
   if (!record.trash) content+=`<div class="actions" style="margin-top:13px">${button('打开','file','open-file',record.id)}${button('Finder 中显示','files','reveal-file',record.id)}${button('复制路径','link','copy-path',record.id)}</div>`;
  } else {
   content=`<div class="attach"><span class="type-mark">${i('file')}</span><div><b>${esc(record.title)}</b><small>${esc(record.summary)}</small></div></div><div class="file-path">${esc(record.body)}</div>${record.trash?'':`<div class="actions" style="margin-top:13px">${button('打开','file','notice','模拟使用系统应用打开文件')}${button('Finder 中显示','files','notice','模拟在 Finder 中显示文件')}${button('复制路径','link','notice','已模拟复制文件路径')}</div>`}`;
  }
 }
 else content=`<p>${esc(record.body)}</p>`;
 const header=record.type==='text'?'':`${titleMarkup}<small>${esc(record.type==='note'&&!record.trash?'更新于 '+record.when:record.summary)}</small>`;
 return `<section class="detail"><div class="detail-top"><span class="chip"${record.type==='file'?' title="仅保存文件引用" aria-description="仅保存文件引用"':''}>${i(icon)} ${title}${record.trash?' · 最近删除':''}</span>${actions}</div>
 <div class="detail-content">${header}${content}</div>
 ${record.trash || record.type!=='note'?`<footer class="detail-foot">${record.trash?'保留至 '+esc(record.retainUntil):esc(record.when)}</footer>`:''}
 ${!quick&&state.multi.length?status(`${state.multi.length} 项已选`,state.filter==='trash'?button('批量恢复','refresh','bulk-restore','','mini-btn')+button('彻底删除…','trash','bulk-delete','','mini-btn danger'):button('批量收藏','star','bulk-star','','mini-btn')+button('删除所选…','trash','bulk-delete','','mini-btn danger')):''}</section>`;
}
function clipboardNotice(){
 const waiting=state.clipboard==='waiting';
 return status(`${i('shield')} ${waiting?'等待剪贴板授权':'剪贴板访问被拒绝'}`,button(waiting?'开启记录':'重试','refresh','clipboard-ready','','mini-btn')+button('系统设置','settings','permission','剪贴板访问','mini-btn'));
}
function productStatus(){
 const permission=state.clipboard==='ready'?'':clipboardNotice();
 if(!live.notice)return permission;
 const color=live.notice.level==='success'?'var(--success)':'var(--danger)';
 return permission+status(`<span style="color:${color}">${esc(live.notice.message)}</span>`);
}
function library(){
 const items=libraryItems();
 const record=items.find(candidate=>String(candidate.id)===String(state.selection))||item(state.selection);
 const rail=`<aside class="rail">${libraryRail()}</aside>`;
 return `<div class="window library-window">${windowBar('ZaFe · 内容库','stack',libraryTools())}
 <div class="work layout-${state.layout}">${rail}${libraryList()}<div id="record-detail" style="display:contents">${detail(record)}</div></div>
 <div id="library-status" style="display:contents">${productStatus()}</div></div>`;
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
const renderedRows=new WeakMap();
function updateList(quick){
 const host=$('records-content');
 const items=quick?quickItems():libraryItems();
 const filter=quick?state.quickFilter:state.filter, query=quick?state.quickQuery:state.query;
 patchMarkup(host,`${listTitle(quick,filter,items)}
 <div class="rows"></div>`,'.rows');
 const rows=host.querySelector('.rows');
 if(!items.length){
  patchMarkup(rows,emptyRows(quick,query,filter));
  return;
 }
 const wanted=new Set(items.map(record=>record.id));
 const previous=new Map();
 for(const row of [...rows.children]){
  const id=row.querySelector('.record-row')?.dataset.value;
  if(wanted.has(id))previous.set(id,row);
  else row.remove();
 }
 const selection=quick?state.quickSelection:state.selection;
 const selectedIDs=new Set(quick?[]:state.multi);
 let cursor=rows.firstChild;
 for(const entry of items){
  const record=live.selectedRecord?.id===entry.id?live.selectedRecord:entry;
  let row=previous.get(record.id);
  const multi=selectedIDs.has(record.id);
  const appearance=[record.type,record.title,record.summary,record.ocrHit?.before,record.ocrHit?.match,record.ocrHit?.after,record.when,record.star,selection===record.id,multi,filter==='trash',quick&&live.copiedID===record.id];
  const rendered=row&&renderedRows.get(row);
  if(!rendered||appearance.some((value,index)=>value!==rendered[index])){
   const template=document.createElement('template');
   template.innerHTML=renderRow(record,selection,quick,multi);
   const next=template.content.firstElementChild;
   if(row)patchNode(row,next);
   else row=next;
   renderedRows.set(row,appearance);
  }
  if(row===cursor)cursor=cursor.nextSibling;
  else rows.insertBefore(row,cursor);
 }
}
function applySnapshot(snapshot){
 const selectionChanged=state.selection!==(snapshot.selection||null);
 if(live.initialized&&selectionChanged){
  window.ZaFeApp.flushPendingNote();
  $('record-detail')?.replaceChildren();
 }
 dataSource='swift';
 updateRecords(snapshot);
 live.notice=snapshot.notice||null;
 live.clipboard=snapshot.clipboard||'ready';
 live.copiedID=snapshot.copiedID||null;
 live.trashSelection=snapshot.trashSelection||null;
 if(!snapshot.selectionOnly)live.counts=snapshot.counts||{};
 state.source=snapshot.options?.source||'all';
 state.favoritesOnly=Boolean(snapshot.options?.favoritesOnly);
 state.filter=snapshot.filter||'all';
 state.query=snapshot.query||'';
 state.layout=snapshot.layout||'columns';
 state.theme=snapshot.theme||'native';
 state.selection=snapshot.selection||null;
 state.multi=snapshot.multi||[];
 state.clipboard=live.clipboard;
 applyTheme();
 if(!live.initialized){
  live.initialized=true;
  $('app').innerHTML=library();
 }else{
  const work=document.querySelector('.work');
  const layout='work layout-'+state.layout;
  if(work.className!==layout)work.className=layout;
  patchMarkup(work.querySelector('.rail'),libraryRail());
  patchMarkup(work.querySelector('.searchbar'),searchBar(false),'#scope-menu');
  patchMarkup($('scope-tags'),scopeTags());
  patchMarkup($('record-detail'),detail(item(state.selection)));
  patchMarkup($('clipboard-indicator'),clipboardIndicator());
  patchMarkup($('library-status'),productStatus());
 }
 updateList(false);
 fitImageHits();
 focusSnapshotField(snapshot.focus);
}
function quickWindowStyle(){
 if(state.reduceTransparency)return 'background:var(--canvas)';
 if(state.theme==='native')return 'background:rgba(246,248,255,.90)';
 return '';
}
function quickAppearanceControls(){
 if(!state.quickAppearance)return '';
 const title=esc(themes.find(([id])=>id===state.theme)?.[1]||themes[0][1]);
 return `<div class="controls-box"><strong>主题</strong><button type="button" class="btn mini-btn" data-act="quick-theme-menu" aria-label="主题：${title}" aria-haspopup="menu">${title}${i('down')}</button></div>`;
}
function quickStatus(){
 return status(quickCount(),
  button('添加文件','add','add-file','','icon-btn ghost')+
  button('新建便签','note','new-note','','icon-btn ghost')+
  goButton('设置','settings','settings','icon-btn ghost'),'quick-status');
}
function quickFeedback(){
 const notice=live.notice;
 const action=notice?.action==='retrySave'?button('重试保存','refresh','quick-notice-action',notice.id,'mini-btn'):
   notice?.action==='relocate'?button('重新定位','files','quick-notice-action',notice.id,'mini-btn'):'';
 const color=notice?.level==='success'?'var(--success)':'var(--danger)';
 return (state.quickDetail&&state.clipboard!=='ready'?clipboardNotice():'')+
   (notice?status(`<span class="notice-message" style="color:${color}">${esc(notice.message)}</span>`,action+button('关闭提示','close','dismiss-quick-notice',notice.id,'icon-btn ghost')):'');
}
function quick(includeRows=true){
 const style=quickWindowStyle();
 return `<div class="window quick-window" ${style?`style="${style}"`:''}>
 ${windowBar(state.quickDetail?'记录详情':'快捷面板',state.quickDetail?'note':'bolt',
   (state.quickDetail?button('返回列表','back','quick-back','','icon-btn'):'')+
   button('外观','sliders','quick-appearance','','icon-btn',state.quickAppearance)+
   button('置于前台','pin','quick-pin','','icon-btn',state.pinned)+
   goButton('打开内容库','columns','library','icon-btn'))}
 <div id="quick-controls">${quickAppearanceControls()}</div>
 <div id="quick-body" style="display:contents">${state.quickDetail?detail(item(state.quickSelection),true):libraryList(true,includeRows)}</div>
 <div id="quick-feedback">${quickFeedback()}</div>
 ${quickStatus()}</div>`;
}
let quickListScrollTop=0;
function applyQuickSnapshot(snapshot){
 const returningToList=state.quickDetail&&!snapshot.detail;
 if(!state.quickDetail&&snapshot.detail){
  quickListScrollTop=document.querySelector('.quick-window .rows')?.scrollTop||0;
 }
 if(live.initialized&&state.quickDetail&&(!snapshot.detail||state.quickSelection!==(snapshot.selection||null))){
  window.ZaFeApp.flushPendingNote();
  $('quick-body')?.replaceChildren();
 }
 dataSource='swift';
 updateRecords(snapshot);
 live.notice=snapshot.notice||null;
 live.clipboard=snapshot.clipboard||'ready';
 live.copiedID=snapshot.copiedID||null;
 live.pinned=Boolean(snapshot.pinned);
 live.appearance=Boolean(snapshot.appearance);
 live.reduceTransparency=Boolean(snapshot.reduceTransparency);
 state.quickFilter=snapshot.filter||'all';
 state.quickQuery=snapshot.query||'';
 state.quickSelection=snapshot.selection||null;
 state.quickDetail=Boolean(snapshot.detail);
 state.quickAppearance=live.appearance;
 state.pinned=live.pinned;
 state.reduceTransparency=live.reduceTransparency;
 state.clipboard=live.clipboard;
 state.theme=snapshot.theme||'native';
 applyTheme();
 live.initialized=true;
 patchMarkup($('app'),quick(false),'#records-content');
 if(!state.quickDetail)updateList(true);
 fitImageHits();
 if(returningToList)document.querySelector('.quick-window .rows').scrollTop=quickListScrollTop;
 focusSnapshotField(snapshot.focus);
}
function preview(){
 const name=esc(state.previewName||'');
 const zoom=state.previewZoom||100;
 return `<div class="window preview-window">${windowBar('快速查看','eye',button('返回','back','close-preview','','mini-btn'))}
 <div class="preview-body"><div class="preview-zoom" style="--preview-scale:${zoom/100}"><img class="preview-image" src="${esc(state.previewURL||'')}" alt="${name}" title="${esc(state.previewDetail||name)}" draggable="false"></div></div>
 ${status(name,button('缩小','','preview-zoom','-10','mini-btn')+`<span class="mono preview-zoom-label">${zoom}%</span>`+button('放大','add','preview-zoom','10','mini-btn')+button('关闭','close','close-preview','','mini-btn'))}</div>`;
}
function applyPreviewSnapshot(snapshot){
 state.previewName=snapshot.name||'';
 state.previewDetail=snapshot.detail||'';
 state.previewURL=snapshot.url||'';
 state.theme=snapshot.theme||'native';
 applyTheme();
 patchMarkup($('app'),preview());
}
function engines(){
 const list=state.engines||[];
 const active=list.find(engine=>engine.id===state.enginesSelected)||list[0];
 if(!active){
  return `<div class="window engine-window">${windowBar('翻译引擎管理','spark',button('完成','check','close-engines','','mini-btn'))}
  ${empty('spark','没有可管理的翻译引擎','',button('添加模型…','add','model-add','','primary'))}</div>`;
 }
 return `<div class="window engine-window">${windowBar('翻译引擎管理','spark',button('添加模型…','add','model-add','','mini-btn primary')+button('完成','check','close-engines','','mini-btn'))}
 <div class="engine-grid"><aside class="rail"><div class="section-label">引擎和顺序</div>${list.map(engine=>`<button data-act="engine-select" data-value="${esc(engine.id)}" aria-pressed="${active.id===engine.id}"><span class="engine-icon">${esc(engine.tag)}</span><span class="ellipsis">${esc(engine.title)}</span>${engine.enabled?'<span aria-label="已启用">✓</span>':''}</button>`).join('')}</aside>
 <section class="form-area"><h3>${esc(active.title)}</h3><div class="setting-group">
 ${formRow('在浮窗中显示',`<input type="checkbox" data-field="engine-enabled" data-engine="${esc(active.id)}" aria-label="启用 ${esc(active.title)}" ${active.enabled?'checked':''}>`)}
 ${formRow('优先级',`<div class="actions">${button('上移','','engine-up',active.id,'mini-btn',undefined,!active.canMoveUp)}${button('下移','','engine-down',active.id,'mini-btn',undefined,!active.canMoveDown)}</div>`,'优先使用排序靠前的可用引擎')}
 ${active.isModel?formRow('协议',`<span class="chip">${esc(active.protocolName||'')}</span>`)+formRow('服务地址',`<span class="mono" style="overflow-wrap:anywhere">${esc(active.address||'')}</span>`)+formRow('模型 ID',`<span class="mono">${esc(active.model||'')}</span>`):''}
 ${(active.engine==='youdao'||active.engine==='deepL')?formRow('官方 API',`<input type="checkbox" data-field="engine-official" data-engine="${esc(active.id)}" aria-label="使用官方 API" ${active.official?'checked':''}>`)+formRow('服务凭据',button('配置…','shield','engine-credentials',active.id,'mini-btn'),active.configured?'已保存':'尚未设置'):''}
 </div><div class="actions">${active.isModel?button('编辑模型…','pen','model-edit',active.id)+button('删除模型…','trash','model-delete',active.id,'danger'):''}</div></section></div></div>`;
}
function updateEngines(){patchMarkup($('app'),engines());}
function applyEnginesSnapshot(snapshot){
 state.engines=snapshot.engines||[];
 state.theme=snapshot.theme||'native';
 if(!state.engines.some(engine=>engine.id===state.enginesSelected)){
  state.enginesSelected=state.engines[0]?.id||null;
 }
 applyTheme();
 updateEngines();
}
const settingsTabs=[['general','通用','settings'],['history','剪贴板历史','clipboard'],['capture','屏幕捕获','crop'],['translate','翻译','language'],['appearance','外观','sliders']];
function shortcutRow(action,title,label,recording){
 const text=recording?'请按快捷键…':label;
 return formRow(title,`<button type="button" class="mini-btn mono" data-act="record-hotkey" data-value="${action}">${esc(text)}</button>`);
}
function settingsStatus(){
 const color=state.notice.level==='success'?'var(--success)':'var(--danger)';
 return status(`<span style="color:${color}">${esc(state.notice.message)}</span>`,'','settings-status');
}
function settings(){
 const tab=state.settingsTab||'general';
 const hotkey=action=>{const entry=(state.hotkeys||[]).find(item=>String(item.action)===String(action));return entry?entry.label:''};
 const recording=state.recordingHotKey;
 let rows;
 if(tab==='general'){
  rows=formRow('登录时启动',toggleInput('login',Boolean(state.loginEnabled),'登录时启动'))
   +(state.loginNeedsApproval?formRow('系统授权',button('在系统设置中允许启动…','shield','login-approval','','mini-btn')):'')
   +(state.loginError?formRow('登录启动',`<span class="hint" style="color:var(--danger)">${esc(state.loginError)}</span>`):'')
   +shortcutRow(1,'快捷面板',hotkey(1),recording===1)
   +formRow('自动固定快捷面板',toggleInput('autoPinNotes',state.autoPinNotes,'自动固定快捷面板'),'在快捷面板中新建或打开便签时自动固定。')
   +formRow('资料库存储',button('在 Finder 中显示','files','reveal-library','','mini-btn'),'~/Library/Application Support/ZaFe/');
 } else if(tab==='history'){
  const label=state.clipboard==='ready'?'记录中':state.clipboard==='waiting'?'等待授权':'拒绝访问';
  const clipboardControl=state.clipboard==='ready'?`<span class="chip">${label}</span>`:
   button(state.clipboard==='waiting'?'开启记录':'重试','refresh','clipboard-ready','','mini-btn')+button('系统设置','settings','permission','','mini-btn');
  rows=formRow('剪贴板访问',clipboardControl)
   +formRow('保留天数',numberField('historyDays',state.historyDays??30,'保留天数',1,3650))
   +formRow('最多条目',numberField('historyCount',state.historyCount??1000,'最多条目',1,100000))
   +formRow('容量上限（MB）',numberField('historyMegabytes',state.historyMegabytes??1000,'容量上限',1,100000))
   +formRow('保留规则',button('应用','check','apply-history','','mini-btn'),'收藏与主动保存的条目长期保留。');
  const stats=state.imageOCR;
  if(stats)rows+=formRow('自动识别图片文字',toggleInput('automaticImageOCR',state.automaticImageOCR,'自动识别图片文字'),
   '仅在本机识别新增图片。文字随图片保存，额外占用磁盘空间。关闭后保留已有索引。')
   +formRow('图片文字搜索',button(stats.paused?'继续':'暂停','', 'pause-images','','mini-btn',undefined,!stats.pending&&!stats.paused),
    `已识别 ${stats.ready} · 无文字 ${stats.empty} · 未识别 ${stats.missing} · 失败 ${stats.failed} · 队列 ${stats.pending}`)
   +'<div class="actions ocr-controls">'+button('补识别历史图片','','backfill-images','','mini-btn',undefined,!stats.missing)
   +button('重试失败项','','retry-images','','mini-btn',undefined,!stats.failed)
   +button('关闭并清除索引…','','clear-index','','mini-btn danger')+'</div>';
 } else if(tab==='capture'){
  rows=formRow('桌面悬浮球',toggleInput('floatingBall',Boolean(state.floatingBall),'桌面悬浮球'))
   +formRow('智能选区',toggleInput('smartSelection',Boolean(state.smartSelection),'智能选区'),'识别界面元素需要辅助功能权限')
   +shortcutRow(2,'开始截图',hotkey(2),recording===2)
   +shortcutRow(3,'剪贴板贴图',hotkey(3),recording===3)
   +shortcutRow(4,'恢复最近贴图',hotkey(4),recording===4)
   +shortcutRow(8,'按住显示全部贴图',hotkey(8),recording===8)
   +formRow('标注工具栏',button('标注设置','sliders','annotation-settings','','mini-btn'))
   +formRow('系统授权',button('管理权限','shield','accessibility-settings','','mini-btn'));
 } else if(tab==='translate'){
  rows=formRow('翻译引擎',button('管理…','spark','translation-settings','','mini-btn'),esc(state.translationSummary||'未启用'))
   +shortcutRow(5,'输入翻译',hotkey(5),recording===5)
   +shortcutRow(6,'剪贴板翻译',hotkey(6),recording===6)
   +shortcutRow(7,'划词翻译',hotkey(7),recording===7)
   +formRow('划词翻译授权',button('系统设置…','shield','accessibility-settings','','mini-btn'));
 } else {
  rows=formRow('内容库布局',select('内容库布局','layout',layouts.map(([id,text])=>[id,text]),state.layout))
   +formRow('窗口主题',select('窗口主题','theme',themes,state.theme));
 }
 const label=(settingsTabs.find(([id])=>id===tab)||settingsTabs[0])[1];
 return `<div class="window set-window">${windowBar('设置','settings',button('返回内容库','back','close-settings','','mini-btn'))}
  <div class="settings-grid"><aside class="rail">${settingsTabs.map(([id,title,icon])=>`<button data-act="settings-tab" data-value="${id}" aria-pressed="${tab===id}">${i(icon)}${title}</button>`).join('')}</aside>
  <section class="form-area"><h3>${label}</h3><div class="setting-group">${rows}</div></section></div>
  ${state.notice?settingsStatus():''}</div>`;
}
function applySettingsSnapshot(snapshot){
 const previousTab=state.settingsTab;
 state.settingsTab=snapshot.tab||'general';
 state.theme=snapshot.theme||'native';
 state.layout=snapshot.layout||'columns';
 state.loginEnabled=Boolean(snapshot.loginEnabled);
 state.loginNeedsApproval=Boolean(snapshot.loginNeedsApproval);
 state.loginError=snapshot.loginError||null;
 state.hotkeys=snapshot.hotkeys||[];
 state.historyDays=snapshot.historyDays??30;
 state.historyCount=snapshot.historyCount??1000;
 state.historyMegabytes=snapshot.historyMegabytes??1000;
 state.clipboard=snapshot.clipboard||'ready';
 state.imageOCR=snapshot.imageOCR;
 state.automaticImageOCR=snapshot.automaticImageOCR;
 state.autoPinNotes=snapshot.autoPinNotes??true;
 state.floatingBall=Boolean(snapshot.floatingBall);
 state.smartSelection=Boolean(snapshot.smartSelection);
 state.translationSummary=snapshot.translationSummary||'未启用';
 state.translationEnabledCount=snapshot.translationEnabledCount||0;
 state.notice=snapshot.notice||null;
 applyTheme();
 updateSettings();
 state.settingsInitialized=true;
 if(previousTab!==state.settingsTab)document.querySelector('.form-area').scrollTop=0;
}
function updateSettings(){patchMarkup($('app'),settings());}
function translationEngineStatus(engine){
 if(engine.expanded)return '';
 if(engine.state==='running')return '翻译中';
 if(engine.state==='success')return '译文就绪';
 if(engine.state==='failure')return '可重试';
 if(!engine.available)return '未配置';
 return state.translationCanTranslate?'点击翻译':'';
}
function translationDictionary(dict,engineID){
 const pronunciations=(dict.pronunciations||[]).map(pron=>`<button class="mini-btn mono" data-act="translate-pronounce" data-value="${esc(dict.word)}|${esc(pron.language)}" title="${esc(pron.phonetic)}">${esc(pron.label)} ${esc(pron.phonetic)}</button>`).join(' ');
 const definitions=(dict.definitions||[]).map(item=>`<div class="translation-definition">${esc(item)}</div>`).join('');
 const forms=(dict.forms||[]).map(item=>`<div class="translation-detail"><strong>${esc(item.label)}</strong> ${esc(item.text)}</div>`).join('');
 const phrases=(dict.phrases||[]).map(item=>`<div class="translation-detail"><strong>${esc(item.label)}</strong> ${esc(item.text)}</div>`).join('');
 return `<div class="translate-dictionary"><div class="actions"><h4>${esc(dict.word)}</h4>${pronunciations}<span class="space"></span><button class="mini-btn" data-act="translate-look-up" data-value="${esc(dict.word)}|${esc(engineID)}">查词</button></div>${definitions}${forms}${phrases}</div>`;
}
function translationEngineResult(engine){
 const run=engine.output;
 if(engine.state==='running')return `<div class="engine-result" role="status">${engine.engine==='youdao'?'正在查询…':'正在翻译…'}</div>`;
 if(engine.state==='failure')return `<div class="engine-result"><p>${esc(engine.failure||'')}</p>${button('重试','refresh','translate-retry',engine.id,'mini-btn')}</div>`;
 const copyButton=run?button(engine.copied?'已复制':'复制译文',engine.copied?'check':'copy','translate-copy',engine.id,'mini-btn'):'';
 return `<div class="engine-result">
 ${run?(run.dictionary?translationDictionary(run.dictionary,engine.id):`<p class="translation-output">${esc(run.text)}</p>`):''}
 ${engine.copyError?`<div class="hint" role="status">${esc(engine.copyError)}</div>`:''}
 <div class="actions">${copyButton}${button('重新翻译','refresh','translate-retry',engine.id,'mini-btn')}</div>
 </div>`;
}
function translationEngineCards(){
 const engines=state.translationEngines||[];
 if(!engines.length)return empty('spark','没有启用的翻译引擎','',button('管理引擎','spark','manage-engines','','mini-btn'));
 return engines.map(engine=>`<div class="engine-card"><button class="engine-head" data-act="translate-engine" data-value="${esc(engine.id)}" aria-expanded="${engine.expanded}" ${!state.translationCanTranslate?'disabled':''}>
 <span class="engine-icon">${esc(engine.tag)}</span><b>${esc(engine.title)}</b><small>${esc(translationEngineStatus(engine))}</small>${i(engine.expanded?'down':'arrow')}</button>
 ${engine.expanded?translationEngineResult(engine):''}</div>`).join('');
}
function translationClipboardHint(){
 if(state.translationText)return '';
 if(state.translationIssue==='clipboardDenied')return '<div class="hint">无法读取剪贴板，可按 ⌘V 粘贴</div>';
 if(state.translationIssue==='clipboardEmpty')return '<div class="hint">剪贴板中没有文本</div>';
 return '';
}
function translation(){
 const modes=`<div class="actions" style="margin-bottom:9px">${[['input','输入翻译'],['clipboard','剪贴板翻译'],['selection','划词翻译']].map(([id,text])=>switchButton(text,'','translate-mode',id,state.translationMode)).join('')}</div>`;
 const header=windowBar('翻译','language',
  button('管理引擎','sliders','manage-engines','','icon-btn')+
  button('置于前台','pin','translation-pin','','icon-btn',state.translationPinned)+
  button('关闭','close','translation-close','','icon-btn ghost'));
 const body=`${modes}<textarea class="translate-source" aria-label="原文" data-field="translationText" spellcheck="false" placeholder="输入原文">${esc(state.translationText)}</textarea>
   <div class="translate-lang"><select class="form-select" data-field="sourceLanguage" aria-label="源语言"><option selected>${esc(state.translationSourceLabel||'自动检测')}</option></select>${i('arrow')}<select class="form-select" data-field="targetLanguage" aria-label="目标语言"><option selected>${esc(state.translationTargetLabel||'简体中文')}</option></select><span class="space"></span><kbd title="优先使用排序靠前的可用引擎">⌘↩</kbd>${button('翻译','language','translate-first','','mini-btn primary',undefined,!state.translationCanTranslate||!(state.translationEngines||[]).length)}</div>
   ${translationClipboardHint()}
   <div id="translation-engines">${translationEngineCards()}</div>`;
 return `<div class="window translate-window">${header}<div class="translate-main">${body}</div></div>`;
}
function applyTranslationSnapshot(snapshot){
 const previousMode=state.translationMode;
 state.translationOrigin=snapshot.origin||'原文';
 state.translationMode=snapshot.mode||'input';
 state.translationText=snapshot.text||'';
 state.translationSourceLabel=snapshot.sourceLabel||'自动识别';
 state.translationTargetLabel=snapshot.targetLabel||'简体中文';
 state.translationIssue=snapshot.issue||null;
 state.translationEngines=snapshot.engines||[];
 state.translationPinned=Boolean(snapshot.pinned);
 state.translationCanTranslate=Boolean(snapshot.canTranslate);
 state.translationFirstTitle=snapshot.firstTitle||null;
 state.translationRunning=snapshot.runningCount||0;
 state.translationSuccess=snapshot.successCount||0;
 state.translationFailure=snapshot.failureCount||0;
 state.theme=snapshot.theme||'native';
 applyTheme();
 patchMarkup($('app'),translation());
 state.translationInitialized=true;
 const source=document.querySelector('[data-field="translationText"]');
 if(previousMode!==state.translationMode&&source&&source.value!==state.translationText)source.value=state.translationText;
}
window.ZaFeViews = {
  readOptions,
  controls: { i, esc, button, status, windowBar, toggleInput, sliderInput, formRow, select },
  state,
  records,
  live,
  item,
  renderLibrary: library,
  renderQuick: quick,
  renderPreview: preview,
  renderEngines: engines,
  renderSettings: settings,
  renderTranslation: translation,
  setState(patch) { Object.assign(state, patch); },
  setRecords(next) { records.length = 0; records.push(...next); },
  setDataSource(mode) { dataSource = mode; if (mode === 'swift') live.initialized = false; },
  updateEngines,
  applySnapshot,
  applyQuickSnapshot,
  applyPreviewSnapshot,
  applyEnginesSnapshot,
  applySettingsSnapshot,
  applyTranslationSnapshot,
  render() {
    document.documentElement.dataset.theme = state.theme;
    document.getElementById('app').innerHTML = library();
  }
};
})();
