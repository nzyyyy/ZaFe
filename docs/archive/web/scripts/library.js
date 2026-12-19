/* Library page: list/detail rendering, filtering and library snapshots. */
(() => {
'use strict';
const V = window.ZaFeViews;
const { state, live, item, updateRecords, listRecords, libraryItems, quickItems, patchMarkup, patchNode,
  applyTheme, focusSnapshotField, activateLiveSource, ocrProgress, clipboardNotice, $ } = V;
const { i, esc, button, goButton, select, windowBar, status, empty } = V.controls;
const { filters, typeInfo, filterGroups } = V.constants;
const { sample } = window.ZaFeFixtures;
const mainLabel = id => ({all:'全部记录',star:'我的收藏'})[id] || filters.find(f=>f[0]===id)[1];
const searchHint = id => ({all:'搜索全部记录',file:'搜索文件名或路径',image:'搜索图片名称、大小或图中文字',star:'搜索收藏'})[id] || '搜索'+mainLabel(id);
const filterDropdown = () => `<select class="form-select" aria-label="分类" data-field="filter">${filterGroups.map(([group,ids])=>`<optgroup label="${group}">${ids.map(id=>`<option value="${id}" ${state.filter===id?'selected':''}>${mainLabel(id)}</option>`).join('')}</optgroup>`).join('')}</select>`;
function libraryRail(){
 return filterGroups.map(([group,ids])=>`<div class="nav-group">${group==='其他'?'':`<div class="section-label">${group}</div>`}${ids.map(id=>{
  const count=V.isLiveSource()?(live.counts[id]||0):listRecords(id,state.query).length;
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

function searchBar(quick){
 const query=quick?state.quickQuery:state.query;
 const hint=searchHint(quick?state.quickFilter:state.filter);
 return `<label class="search">${i('search')}<input spellcheck="false" aria-label="${hint}" placeholder="${hint}" type="search" data-field="${quick?'quickQuery':'query'}" value="${esc(query)}"></label>
 ${quick?'':filterDropdown()+filterTools()}`;
}
function quickTabs(){
 return `<div class="quick-filter">${filters.filter(([id])=>id!=='trash').map(([id,label])=>`<button data-act="quick-filter" data-value="${id}" aria-pressed="${state.quickFilter===id}">${id==='star'?i('star'):''}${label}</button>`).join('')}</div>`;
}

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
 <button type="button" class="record-row" data-kind="${record.type}" ${quick?'':`aria-pressed="${selected}" data-multi="${multi}"`} data-act="${quick?'quick-record':'record'}" data-value="${record.id}" ${quick?'':`data-record="${record.id}"`} ${V.isLiveSource() ? 'draggable="true"' : ''}>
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
 if(!query&&filter==='image'&&V.isLiveSource())return empty('image','暂无图片','复制图片后可在本机识别图中文字。',button('图片文字搜索设置','ocr','ocr-settings'));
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
 const liveMode = V.isLiveSource();
 const [title,icon]=typeInfo[record.type]||['记录','rect'];
 const copied = liveMode && String(live.copiedID) === String(record.id);
 const actions=record.trash?button('恢复','refresh','restore',record.id)+button('彻底删除','trash','delete',record.id,'danger'):
 button(record.star?'取消收藏':'收藏','star','star',record.id,'icon-btn',Boolean(record.star))+
 (record.type==='note'?button('放到桌面','desktop','desktop-note',record.id,'icon-btn')+button('插入附件','image','attach',record.id,'icon-btn'):
   button('贴到桌面','desktop','pin-record',record.id,'icon-btn')+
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
 activateLiveSource();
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

V.renderLibrary = library;
V.applySnapshot = applySnapshot;
V.updateList = updateList;
V.detail = detail;
V.libraryList = libraryList;
V.readOptions = readOptions;
V.fitImageHits = fitImageHits;
V.render = () => {
  document.documentElement.dataset.theme = state.theme;
  document.getElementById('app').innerHTML = library();
};
})();
