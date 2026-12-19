/* Translation panel page and snapshot application. */
(() => {
'use strict';
const V = window.ZaFeViews;
const { state, patchMarkup, applyTheme, $ } = V;
const { i, esc, button, windowBar, status, empty, select, switchButton } = V.controls;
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

V.renderTranslation = translation;
V.applyTranslationSnapshot = applyTranslationSnapshot;
})();
