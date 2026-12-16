/* Quick Look / attachment preview page. */
(() => {
'use strict';
const V = window.ZaFeViews;
const { state, patchMarkup, applyTheme, $ } = V;
const { esc, button, status, windowBar } = V.controls;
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

V.renderPreview = preview;
V.applyPreviewSnapshot = applyPreviewSnapshot;
})();
