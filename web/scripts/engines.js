/* Translation engine management page. */
(() => {
'use strict';
const V = window.ZaFeViews;
const { state, patchMarkup, applyTheme, $ } = V;
const { i, esc, button, windowBar, empty, formRow } = V.controls;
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

V.renderEngines = engines;
V.updateEngines = updateEngines;
V.applyEnginesSnapshot = applyEnginesSnapshot;
})();
