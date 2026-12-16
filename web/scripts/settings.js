/* Settings page and snapshot application. */
(() => {
'use strict';
const V = window.ZaFeViews;
const { state, patchMarkup, applyTheme, $ } = V;
const { i, esc, button, windowBar, status, formRow, toggleInput, numberField, select } = V.controls;
const { layouts, themes } = V.constants;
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

V.renderSettings = settings;
V.applySettingsSnapshot = applySettingsSnapshot;
})();
