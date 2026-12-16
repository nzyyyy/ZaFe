/* Quick panel page and snapshot application. */
(() => {
'use strict';
const V = window.ZaFeViews;
const { state, live, item, updateRecords, quickItems, patchMarkup, applyTheme, focusSnapshotField, activateLiveSource,
  ocrProgress, clipboardNotice, updateList, detail, libraryList, fitImageHits, $ } = V;
const { i, esc, button, goButton, status, windowBar } = V.controls;
const { themes } = V.constants;
function quickCount(){
 return state.quickDetail?'':`<span class="quick-count">${state.quickQuery.trim()?'找到 ':''}${quickItems().length} 项${ocrProgress(state.quickQuery)}</span>`;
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
 activateLiveSource();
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

V.renderQuick = quick;
V.applyQuickSnapshot = applyQuickSnapshot;
})();
