/* Product entry. Swift drives data through window.ZaFeApp.applySnapshot. */
(() => {
'use strict';
const view = window.ZaFeViews;
if (!view) throw new Error('ZaFeViews is not loaded');

const params = new URLSearchParams(location.search);
const boot = window.ZAFE_BOOT || {};
if (boot.capture) {
  window.ZaFeCapture.boot(boot.capture);
  window.ZAFE_READY = true;
  return;
}
const liveMode = boot.mode === 'live' || params.get('mode') === 'live';
const quickMode = boot.mode === 'quick' || params.get('mode') === 'quick';
const settingsMode = boot.mode === 'settings' || params.get('mode') === 'settings';
const translationMode = boot.mode === 'translation' || params.get('mode') === 'translation';
const previewMode = boot.mode === 'preview' || params.get('mode') === 'preview';
const enginesMode = boot.mode === 'engines' || params.get('mode') === 'engines';
const nativeWindow = boot.window === 'native' || params.get('window') === 'native';
const bridge = window.webkit && window.webkit.messageHandlers ? window.webkit.messageHandlers.zafe : null;

if (nativeWindow) document.documentElement.classList.add('native-window');
if (quickMode) {
  document.documentElement.classList.add('quick-mode');
  document.getElementById('app').tabIndex = -1;
}
function focusQuickPanel() {
  document.getElementById('app').focus({ preventScroll: true });
}
if (translationMode) document.documentElement.classList.add('translation-mode');
if (previewMode) document.documentElement.classList.add('preview-mode');
if (enginesMode) document.documentElement.classList.add('engines-mode');
if (settingsMode) document.documentElement.classList.add('settings-mode');

if (enginesMode) {
  view.setDataSource('swift');
  view.setState({
    theme: params.get('theme') || 'native', engines: [], enginesSelected: null
  });
  document.documentElement.dataset.theme = view.state.theme;
  document.getElementById('app').innerHTML = view.renderEngines();
} else if (previewMode) {
  view.setDataSource('swift');
  view.setState({
    theme: params.get('theme') || 'native', previewName: '', previewURL: '',
    previewDetail: '', previewZoom: 100
  });
  document.documentElement.dataset.theme = view.state.theme;
  document.getElementById('app').innerHTML = view.renderPreview();
} else if (translationMode) {
  view.setDataSource('swift');
  view.setState({
    theme: params.get('theme') || 'native',
    translationOrigin: '原文', translationText: '', translationEngines: [],
    translationSourceLabel: '自动识别', translationTargetLabel: '简体中文',
    translationIssue: null, translationPinned: false, translationCanTranslate: false,
    translationFirstTitle: null, translationRunning: 0, translationSuccess: 0,
    translationFailure: 0
  });
  document.documentElement.dataset.theme = view.state.theme;
  document.getElementById('app').innerHTML = view.renderTranslation();
} else if (settingsMode) {
  view.setDataSource('swift');
  view.setState({
    theme: params.get('theme') || 'native', settingsTab: 'general',
    recordingHotKey: null
  });
  document.documentElement.dataset.theme = view.state.theme;
  document.getElementById('app').innerHTML = view.renderSettings();
} else if (quickMode) {
  view.setDataSource('swift');
  view.setState({
    theme: params.get('theme') || 'native', quickFilter: 'all', quickQuery: '',
    quickSelection: null, quickDetail: false, quickAppearance: false,
    pinned: false, reduceTransparency: false
  });
  document.documentElement.dataset.theme = view.state.theme;
  document.getElementById('app').innerHTML = view.renderQuick();
} else if (liveMode) {
  view.setDataSource('swift');
  view.setState({ theme: params.get('theme') || 'native', layout: params.get('layout') || 'columns' });
  document.documentElement.dataset.theme = view.state.theme;
  document.getElementById('app').innerHTML = view.renderLibrary();
} else {
  const patch = {};
  if (params.has('theme')) patch.theme = params.get('theme');
  if (params.has('layout')) patch.layout = params.get('layout');
  if (params.has('filter')) patch.filter = params.get('filter');
  if (params.has('query')) patch.query = params.get('query');
  if (params.has('selection')) patch.selection = Number(params.get('selection'));
  if (params.has('multi')) patch.multi = JSON.parse(params.get('multi'));
  if (params.has('clipboard')) patch.clipboard = params.get('clipboard');
  if (params.has('state')) Object.assign(patch, JSON.parse(params.get('state')));
  view.setState(patch);
  view.render();
}

async function post(action, payload = {}) {
  if (!bridge) return null;
  try {
    return await bridge.postMessage({ action, payload });
  } catch (error) {
    console.error('ZaFe bridge:', action, error);
    return null;
  }
}

// AppKit needs the title bar geometry before dispatching the mouse-down to WebKit.
let observedTitlebarSpacer;
const titlebarObserver = boot.window === 'panel' && (quickMode || translationMode) && bridge
  ? new ResizeObserver(reportPanelDragRegion) : null;
function reportPanelDragRegion() {
  const spacer = document.querySelector('.titlebar > .space');
  if (!spacer) {
    void post('panelDragRegion');
    return;
  }
  const { x, y, height } = spacer.parentElement.getBoundingClientRect();
  const width = spacer.getBoundingClientRect().right - x;
  void post('panelDragRegion', { x, y, width, height, viewportWidth: window.innerWidth });
}
function observePanelTitlebar() {
  if (!titlebarObserver) return;
  const spacer = document.querySelector('.titlebar > .space');
  if (spacer !== observedTitlebarSpacer) {
    titlebarObserver.disconnect();
    observedTitlebarSpacer = spacer;
    if (spacer) {
      titlebarObserver.observe(spacer.parentElement);
      titlebarObserver.observe(spacer);
    }
  }
  reportPanelDragRegion();
}
observePanelTitlebar();

function recordByID(id) {
  return view.item(id);
}

function selectedIDs() {
  return Array.from(view.state.multi || []);
}

let noteTimer = null;
let queryTimer = null;
let translationTimer = null;
let composing = false;
let recordingHotKey = null;

const carbonKeyCodes = {
  KeyA: 0, KeyS: 1, KeyD: 2, KeyF: 3, KeyH: 4, KeyG: 5, KeyZ: 6, KeyX: 7, KeyC: 8, KeyV: 9,
  KeyB: 11, KeyQ: 12, KeyW: 13, KeyE: 14, KeyR: 15, KeyY: 16, KeyT: 17,
  Digit1: 18, Digit2: 19, Digit3: 20, Digit4: 21, Digit6: 22, Digit5: 23, Equal: 24,
  Digit9: 25, Digit7: 26, Minus: 27, Digit8: 28, Digit0: 29, BracketRight: 30,
  KeyO: 31, KeyU: 32, BracketLeft: 33, KeyI: 34, KeyP: 35, Enter: 36,
  KeyL: 37, KeyJ: 38, Quote: 39, KeyK: 40, Semicolon: 41, Backslash: 42,
  Comma: 43, Slash: 44, KeyN: 45, KeyM: 46, Period: 47, Tab: 48, Space: 49,
  Backspace: 51, Escape: 53,
  ArrowLeft: 123, ArrowRight: 124, ArrowDown: 125, ArrowUp: 126,
  F1: 122, F2: 120, F3: 99, F4: 118, F5: 96, F6: 97, F7: 98, F8: 100, F9: 101, F10: 109, F11: 103, F12: 111
};

const noteSaves = new Set();
function flushNote() {
  if (composing) return Promise.resolve(false);
  if (noteTimer) { clearTimeout(noteTimer); noteTimer = null; }
  const id = quickMode ? view.state.quickSelection : view.state.selection;
  for (const key of ['body', 'title']) {
    const field = document.querySelector(`[data-field="note-${key}"]`);
    if (!field || field.dataset.dirty !== 'true') continue;
    const value = field.value, base = field.defaultValue;
    field.dataset.dirty = 'false';
    field.defaultValue = value;
    const save = post(key === 'body' ? 'updateNoteBody' : 'updateNoteTitle', { id, base, [key]: value })
      .then(result => {
        noteSaves.delete(save);
        if (field.notePending === save) {
          delete field.notePending;
          if (!result?.ok) {
            field.defaultValue = base;
            field.dataset.dirty = 'true';
          }
        }
        return Boolean(result?.ok);
      });
    field.notePending = save;
    noteSaves.add(save);
  }
  return Promise.all([...noteSaves]).then(results => results.every(Boolean));
}

// Keep the composition target alive, even when an image turns the note into a read-only preview.
const deferredNoteSnapshots = [];
function applyNoteSnapshot(snapshot, quick) {
  if (composing) {
    if (!snapshot.selectionOnly) deferredNoteSnapshots.length = 0;
    deferredNoteSnapshots.push([snapshot, quick]);
    return;
  }
  if (snapshot.records?.some(record => record.id === snapshot.selection && record.note?.editable === false)) flushNote();
  if (quick) { view.applyQuickSnapshot(snapshot); observePanelTitlebar(); }
  else view.applySnapshot(snapshot);
}

function scheduleNoteSave() {
  if (composing) return;
  if (noteTimer) clearTimeout(noteTimer);
  noteTimer = setTimeout(() => { noteTimer = null; flushNote(); }, 300);
}

function scheduleQuery(value, action = 'setQuery') {
  if (queryTimer) clearTimeout(queryTimer);
  queryTimer = setTimeout(() => { queryTimer = null; post(action, { query: value }); }, 15);
}

function scheduleTranslationText(value) {
  if (translationTimer) clearTimeout(translationTimer);
  translationTimer = setTimeout(() => {
    translationTimer = null;
    post('setTranslationText', { text: value });
  }, 150);
}

function selectRecord(id, modifiers = {}) {
  flushNote();
  post('selectRecord', { id, shift: Boolean(modifiers.shift), command: Boolean(modifiers.command) });
}

function moveSelection(delta, extend) {
  const records = view.live.records;
  if (!records.length) return;
  const current = records.findIndex(record => String(record.id) === String(view.state.selection));
  const next = Math.max(0, Math.min(records.length - 1, (current < 0 ? 0 : current) + delta));
  selectRecord(records[next].id, { shift: extend });
}

function imageTextAction(id, action, delta=0) {
  const record=recordByID(id);
  if(!record)return;
  const hit=record.ocrHit;
  const index=hit?(hit.index+delta+hit.count)%hit.count:0;
  return post(action,{id,index,revision:record.ocrRevision,query:quickMode?view.state.quickQuery:view.state.query});
}
const actions = {
  'ocr-settings': () => post('openOCRSettings'),
  'ocr-prev': id => imageTextAction(id,'moveImageHit',-1),
  'ocr-next': id => imageTextAction(id,'moveImageHit',1),
  'ocr-view': id => imageTextAction(id,'viewImageText'),
  'ocr-copy': id => imageTextAction(id,'copyImageLine'),
  'index-image': id => post('indexImage',{id}),
  'backfill-images': () => post('backfillImages'),
  'retry-images': () => post('retryImages'),
  'pause-images': () => post('pauseImages'),
  'clear-index': () => post('clearImageIndex'),
  record: (value, event) => selectRecord(value, { shift: event.shiftKey, command: event.metaKey || event.ctrlKey }),
  'quick-copy': id => post('quickCopy', { id }),
  'quick-record': value => { flushNote(); post('quickOpen', { id: value }); },
  'quick-filter': value => { flushNote(); post('quickFilter', { filter: value }); },
  'quick-back': () => { flushNote(); post('quickBack'); },
  'quick-pin': () => post('togglePin'),
  'quick-appearance': () => { flushNote(); post('toggleAppearance'); },
  'quick-theme-menu': (_, event, control) => {
    const { x, y, width, height } = control.getBoundingClientRect();
    post('showThemeMenu', { x, y, width, height });
  },
  'quick-notice-action': id => post('performNoticeAction', { id }),
  'dismiss-quick-notice': id => post('dismissNotice', { id }),
  'settings-tab': value => post('setSettingsTab', { tab: value }),
  'close-settings': () => post('returnToLibrary'),
  'annotation-command': title => changeAnnotation(title, ''),
  'record-hotkey': value => {
    post("recordingShortcut", {active:true});
    recordingHotKey = Number(value);
    view.state.recordingHotKey = recordingHotKey;
  },
  'apply-history': () => {
    const read = key => Number(document.querySelector(`[data-field="${key}"]`)?.value || 0);
    post('applyHistory', {
      days: read('historyDays'), count: read('historyCount'), mb: read('historyMegabytes')
    });
  },
  'reveal-library': () => post('revealLibrary'),
  'login-approval': () => post('openLoginSettings'),
  'annotation-settings': () => post('openAnnotationSettings'),
  'accessibility-settings': () => post('openAccessibilitySettings'),
  'open-engine': id => post('openEngine', {id}),
  'engine-select': value => {
    view.setState({ enginesSelected: value });
    view.updateEngines();
  },
  'engine-up': value => post('moveEngine', { id: value, direction: 'up' }),
  'engine-down': value => post('moveEngine', { id: value, direction: 'down' }),
  'model-add': () => post('addModel'),
  'model-edit': value => post('editModel', { id: value }),
  'model-delete': value => post('deleteModel', { id: value }),
  'engine-credentials': value => post('configureCredentials', { id: value }),
  'close-engines': () => post('closeEngines'),
  'close-preview': () => post('closePreview'),
  'preview-zoom': value => {
    const next = Math.min(150, Math.max(50, (view.state.previewZoom || 100) + Number(value)));
    view.setState({ previewZoom: next });
    const image = document.querySelector('.preview-zoom');
    if (image) image.style.setProperty('--preview-scale', String(next / 100));
    const label = document.querySelector('.preview-zoom-label');
    if (label) label.textContent = `${next}%`;
  },
  'translate-engine': value => post('translateEngine', { id: value }),
  'translate-mode': value => post('switchTranslationMode', { mode: value }),
  'translate-first': () => post('translateFirst'),
  'translate-copy': value => post('copyTranslation', { id: value }),
  'translate-retry': value => post('retryTranslation', { id: value }),
  'manage-engines': () => post('manageTranslationEngines'),
  'translation-pin': () => post('toggleTranslationPin'),
  'translation-close': () => post('closeTranslation'),
  'translate-source-language': () => post('chooseSourceLanguage'),
  'translate-target-language': () => post('chooseTargetLanguage'),
  'translate-pronounce': value => {
    const [word, language] = value.split('|');
    post('pronounce', { word, language });
  },
  'translate-look-up': value => {
    const [word, id] = value.split('|');
    post('lookUp', { word, id });
  },
  scope: action => {
    flushNote();
    post('setFilter', { filter: action === 'global' ? 'all' : view.state.filter, ...view.readOptions(action) });
  },
  filter: value => { flushNote(); post('setFilter', { filter: value }); },
  copy: value => post('copy', { id: value }),
  star: value => post('toggleFavorite', { id: value }),
  delete: value => post('delete', { ids: value ? [value] : selectedIDs() }),
  restore: value => post('restore', { ids: value ? [value] : selectedIDs() }),
  'bulk-star': () => post('toggleFavorite', { ids: selectedIDs() }),
  'bulk-delete': () => post('delete', { ids: selectedIDs() }),
  'bulk-restore': () => post('restore', { ids: selectedIDs() }),
  'clear-search': () => {
    clearTimeout(queryTimer);
    queryTimer = null;
    const input = document.querySelector(quickMode ? '[data-field="quickQuery"]' : '[data-field="query"]');
    if (input) input.value = '';
    post(quickMode ? 'quickQuery' : 'setQuery', { query: '' });
  },
  'add-file': () => post('chooseFiles'),
  'new-note': () => { flushNote(); post('newNote'); },
  appearance: () => { flushNote(); post('showAppearance'); },
  settings: () => { flushNote(); post('openSettings'); },
  go: value => { flushNote(); if (value === 'quick') post('openQuickPanel'); else if (value === 'library') post('openManager'); else if (value === 'settings') post('openSettings'); },
  'open-preview': value => post('preview', { id: value }),
  'pin-record': value => post('pinRecord', { id: value }),
  'save-image': value => post('saveImage', { id: value }),
  convert: value => post('convertToNote', { id: value }),
  'desktop-note': async value => { if (await flushNote()) post('desktopNote', { id: value }); },
  attach: value => { flushNote(); post('openNativeNoteEditor', { id: value }); },
  'open-native-note': value => { flushNote(); post('openNativeNoteEditor', { id: value }); },
  'open-file': value => post('openFile', { id: value }),
  'reveal-file': value => post('revealFile', { id: value }),
  'copy-path': value => post('copy', { id: value, pathsOnly: true }),
  'clipboard-ready': () => post('resumeClipboard'),
  permission: () => post('openClipboardSettings'),
  'close-quick-panel': () => post('closeQuickPanel'),
  notice: () => {}
};

if (quickMode) {
  document.addEventListener('mousedown', event => {
    const button = event.target.closest('button');
    if (event.button !== 0 || !button || button.draggable) return;
    event.preventDefault();
    focusQuickPanel();
  });
}

if (liveMode || quickMode) {
  document.addEventListener('contextmenu', async event => {
    const target = event.target;
    if (target.closest('input:not([type="checkbox"]), textarea, [contenteditable="true"]')) return;
    const row = target.closest('.record-row, .quick-copy');
    const selection = window.getSelection();
    if (!row && selection && !selection.isCollapsed && selection.containsNode(target, true)) return;
    event.preventDefault();

    const id = row?.dataset.value || (target.closest('.detail') &&
      (quickMode ? view.state.quickSelection : view.state.selection));
    if (!id) return;
    flushNote();
    const result = await post('recordMenu', { id });
    if (result?.command) actions[result.command](id);
  });
}

document.addEventListener('click', event => {
  const control = event.target.closest('[data-act]');
  if (!control) return;
  const handler = actions[control.dataset.act];
  if (!handler) return;
  event.preventDefault();
  if (quickMode && event.detail > 0 && control.matches('button')) focusQuickPanel();
  handler(control.dataset.value || '', event, control);
});

document.addEventListener('input', event => {
  const field = event.target.dataset.field;
  if (field === 'query') { scheduleQuery(event.target.value); return; }
  if (field === 'quickQuery') { scheduleQuery(event.target.value, 'quickQuery'); return; }
  if (field === 'translationText') { scheduleTranslationText(event.target.value); return; }
  if (field === 'note-title' || field === 'note-body') {
    if (field === 'note-body') {
      const sheet = event.target.closest('.note-sheet');
      if (sheet) sheet.dataset.noteText = event.target.value;
    }
    event.target.dataset.dirty = 'true';
    if (!composing) scheduleNoteSave();
  }
});

async function changeAnnotation(title,value) {
  const result=await post('annotationChange',{page:view.state.settingsTab,title,value});
  if(!result?.ok){
    const field=document.querySelector('[data-field="'+CSS.escape('annotation:'+title)+'"]');
    field?.setCustomValidity(result?.error||'无法保存设置');
    field?.reportValidity();
  }
}
document.addEventListener('change', event => {
  const field = event.target.dataset.field;
  if (!field) return;
  if (field.startsWith('annotation:')) {
    event.target.setCustomValidity('');
    if (!event.target.reportValidity()) return;
    changeAnnotation(field.slice(11),event.target.type==='checkbox'?String(event.target.checked):event.target.value);
    return;
  }
  if (field === 'theme') { post('setTheme', { theme: event.target.value }); return; }
  if (field === 'layout') { post('setLayout', { layout: event.target.value }); return; }
  if (field === 'login') { post('setLogin', { enabled: event.target.checked }); return; }
  if (field === 'automaticImageOCR') { post('setAutomaticImageOCR', { enabled: event.target.checked }); return; }
  if (field === 'autoPinNotes') { post('setAutoPinNotes', { enabled: event.target.checked }); return; }
  if (field === 'floatingBall') { post('setFloatingBall', { enabled: event.target.checked }); return; }
  if (field === 'smartSelection') { post('setSmartSelection', { enabled: event.target.checked }); return; }
  if (field === 'engine-enabled') {
    post('setEngineEnabled', { id: event.target.dataset.engine, enabled: event.target.checked });
    return;
  }
  if (field === 'engine-official') {
    post('setOfficialAPI', { id: event.target.dataset.engine, enabled: event.target.checked });
    return;
  }
  if (field === 'filter') { flushNote(); post('setFilter', { filter: event.target.value }); }
  if (field === 'trash-check') post('toggleTrashCheck', { id: event.target.value, checked: event.target.checked });
  if (field === 'trash-all') post('setTrashSelection', { all: event.target.checked });
});

document.addEventListener('mousedown', event => {
  if (!translationMode) return;
  const select = event.target.closest('select[data-field="sourceLanguage"],select[data-field="targetLanguage"]');
  if (!select) return;
  event.preventDefault();
  post(select.dataset.field === 'sourceLanguage' ? 'chooseSourceLanguage' : 'chooseTargetLanguage');
});

document.addEventListener('compositionstart', event => {
  if (event.target.matches('[data-field="note-title"],[data-field="note-body"]')) composing = true;
  if (event.target.matches('[data-field="translationText"]')) post('translationComposition', { composing: true });
});

document.addEventListener('compositionend', event => {
  if (event.target.matches('[data-field="note-title"],[data-field="note-body"]')) {
    composing = false;
    event.target.dataset.dirty = 'true';
    scheduleNoteSave();
    for (const args of deferredNoteSnapshots.splice(0)) applyNoteSnapshot(...args);
  }
  if (event.target.matches('[data-field="translationText"]')) {
    post('translationComposition', { composing: false });
    scheduleTranslationText(event.target.value);
  }
});

document.addEventListener('focusin', event => {
  if (event.target.matches('[data-field="note-title"],[data-field="note-body"],[data-field="query"],[data-field="quickQuery"]')) {
    post('editorFocus', { focused: true });
  }
});

document.addEventListener('focusout', event => {
  if (event.target.matches('[data-field="note-title"],[data-field="note-body"],[data-field="query"],[data-field="quickQuery"]')) {
    post('editorFocus', { focused: false });
  }
});

document.addEventListener('blur', event => {
  if (event.target.matches('[data-field="note-title"],[data-field="note-body"]')) flushNote();
}, true);

function keyLabel(event) {
  const names = { Space: 'Space', Enter: 'Return', Tab: 'Tab', Backspace: 'Delete', ArrowLeft: '←', ArrowRight: '→', ArrowDown: '↓', ArrowUp: '↑' };
  if (names[event.code]) return names[event.code];
  if (/^F\d{1,2}$/.test(event.code)) return event.code;
  if (event.key.length === 1) return event.key.toUpperCase();
  return event.code;
}

function handleHotKeyRecording(event) {
  event.preventDefault();
  event.stopPropagation();
  if (event.key === 'Escape') {
    post('recordingShortcut', {active:false});
    recordingHotKey = null;
    view.state.recordingHotKey = null;
    return;
  }
  if (['Control', 'Shift', 'Alt', 'Meta'].includes(event.key)) return;
  let modifiers = 0;
  if (event.ctrlKey) modifiers |= 4096;
  if (event.altKey) modifiers |= 2048;
  if (event.shiftKey) modifiers |= 512;
  if (event.metaKey) modifiers |= 256;
  if (!(modifiers & (4096 | 2048 | 256))) return;
  const code = carbonKeyCodes[event.code];
  if (code === undefined) return;
  let label = '';
  if (event.ctrlKey) label += '⌃';
  if (event.altKey) label += '⌥';
  if (event.shiftKey) label += '⇧';
  if (event.metaKey) label += '⌘';
  label += keyLabel(event);
  post('setHotKey', { action: recordingHotKey, code, modifiers, label });
  recordingHotKey = null;
  view.state.recordingHotKey = null;
}

document.addEventListener('keydown', event => {
  if (event.isComposing) return;
  if (recordingHotKey != null && settingsMode) { handleHotKeyRecording(event); return; }
  if (previewMode) {
    if (event.key === 'Escape') { event.preventDefault(); post('closePreview'); }
    return;
  }
  if (enginesMode) {
    if (event.key === 'Escape') { event.preventDefault(); post('closeEngines'); }
    return;
  }
  if (translationMode) {
    const select = event.target.closest?.('select[data-field="sourceLanguage"],select[data-field="targetLanguage"]');
    if (select && (event.key === 'Enter' || event.key === ' ')) {
      event.preventDefault();
      post(select.dataset.field === 'sourceLanguage' ? 'chooseSourceLanguage' : 'chooseTargetLanguage');
    }
    return;
  }
  const editing = event.target.matches('input,textarea');
  if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'f') {
    event.preventDefault();
    const input = document.querySelector(quickMode ? '[data-field="quickQuery"]' : '[data-field="query"]');
    if (input) { input.focus(); input.select(); }
    return;
  }
  if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'n') {
    event.preventDefault();
    flushNote();
    post('newNote');
    return;
  }
  if (event.key === 'Escape') {
    if (editing) { event.target.blur(); return; }
    if (quickMode) {
      if (view.state.quickDetail) { post('quickBack'); event.preventDefault(); return; }
      if (view.state.quickAppearance) { post('toggleAppearance'); event.preventDefault(); return; }
      post('closeQuickPanel');
      event.preventDefault();
      return;
    }
    const input = document.querySelector('[data-field="query"]');
    if (input && input.value) {
      input.value = '';
      post('setQuery', { query: '' });
      event.preventDefault();
    }
    return;
  }
  if (editing || quickMode) return;
  if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
    event.preventDefault();
    moveSelection(event.key === 'ArrowDown' ? 1 : -1, event.shiftKey);
    return;
  }
  if (event.key === 'Enter' || ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'c')) {
    const id = view.state.selection;
    if (id) { event.preventDefault(); post('copy', { id }); }
  }
});

document.addEventListener('dblclick', event => {
  const row = event.target.closest('.record-row[data-kind="file"]');
  if (row) post('openFile', { id: row.dataset.value });
});

document.addEventListener('error', event => {
  if (event.target.matches('.preview-image')) event.target.classList.add('is-missing');
}, true);

const preparedDragURLs = new Map();
function prefetchDrag(row) {
  if (!bridge || !row || row.dataset.kind !== 'image') return;
  const id = row.dataset.value;
  if (!id || preparedDragURLs.has(id)) return;
  preparedDragURLs.set(id, '');
  post('prepareDrag', { id }).then(result => {
    if (result && result.ok && result.url) preparedDragURLs.set(id, result.url);
    else preparedDragURLs.delete(id);
  });
}

document.addEventListener('mouseover', event => prefetchDrag(event.target.closest?.('.record-row')));
document.addEventListener('pointerdown', event => prefetchDrag(event.target.closest?.('.record-row')));

document.addEventListener('dragstart', event => {
  const row = event.target.closest('.record-row');
  if (!row || !view.live.records.length) return;
  const record = recordByID(row.dataset.value);
  if (!record) return;
  event.dataTransfer.effectAllowed = 'copy';
  let dragURLs = record.dragURLs && record.dragURLs.length ? record.dragURLs : [];
  if (!dragURLs.length) {
    const prepared = preparedDragURLs.get(String(record.id));
    if (prepared) dragURLs = [prepared];
  }
  if (record.type === 'text') {
    event.dataTransfer.setData('text/plain', record.body || '');
  } else if (dragURLs.length) {
    event.dataTransfer.setData('text/uri-list', dragURLs.join('\r\n'));
    const paths = record.dragPaths && record.dragPaths.length ? record.dragPaths : dragURLs;
    event.dataTransfer.setData('text/plain', paths.join('\n'));
  } else {
    event.preventDefault();
  }
});

window.ZaFeApp = {
  ready: true,
  applyState(patch) { view.setState(patch); view.render(); },
  applySnapshot(snapshot) { applyNoteSnapshot(snapshot, false); },
  applyQuickSnapshot(snapshot) { applyNoteSnapshot(snapshot, true); },
  async prepareQuickPresentation(waitForPaint) {
    clearTimeout(queryTimer);
    queryTimer = null;
    focusQuickPanel();
    const search = document.querySelector('[data-field="quickQuery"]');
    if (search) search.value = view.state.quickQuery;
    const rows = document.querySelector('.quick-window .rows');
    if (rows) rows.scrollTop = 0;
    if (waitForPaint) {
      await Promise.race([
        new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))),
        new Promise(resolve => setTimeout(resolve, 100))
      ]);
    }
  },
  applyPreviewSnapshot(snapshot) { view.applyPreviewSnapshot(snapshot); },
  applyEnginesSnapshot(snapshot) { view.applyEnginesSnapshot(snapshot); },
  applySettingsSnapshot(snapshot) {
    if(snapshot.tab!==view.state.settingsTab)recordingHotKey=view.state.recordingHotKey=null;
    view.applySettingsSnapshot(snapshot);
  },
  applyTranslationSnapshot(snapshot) { view.applyTranslationSnapshot(snapshot); observePanelTitlebar(); },
  setNativeWindow(enabled) { document.documentElement.classList.toggle('native-window', Boolean(enabled)); },
  flushPendingNote() { return flushNote(); },
  render() { view.render(); }
};
window.ZAFE_READY = true;
})();
