(() => {
'use strict';

const { i, esc, button, toggleInput, status, select, windowBar, formRow, sliderInput } = window.ZaFeViews.controls;

function drop(snapshot) {
  return `<div class="drop-pop" data-active="${snapshot.targeted}" role="status">
    ${i('drop')}<strong>${snapshot.targeted ? '松手添加文件引用' : '拖到这里添加文件'}</strong>
  </div>`;
}

function recording(snapshot) {
  const { phase, message, clock } = snapshot;
  const preparing = phase === 'ready' || phase === 'starting';
  const paused = phase === 'paused';
  const busy = phase === 'starting' || phase === 'finishing';
  const audioOptions = [
    ['systemAudio', '系统声音'],
    ['microphone', '麦克风'],
    ['showMouseClicks', '显示点击']
  ];
  return `<div class="record-control" aria-label="录屏控制">
    ${preparing ? `${i('record')} <strong>${busy ? '正在启动…' : '录屏选项'}</strong>
      ${audioOptions.map(([key, label]) => `<label class="chip">${toggleInput(key, snapshot[key], label, busy)} ${label}</label>`).join('')}
      ${button('取消','close','cancel','','mini-btn')}${button('开始录屏','record','start','','mini-btn primary',undefined,busy)}`
    : `<span class="recording-dot" aria-hidden="true"></span>
      <strong>${busy ? '正在保存…' : paused ? '已暂停' : '录制中'}</strong>
      <time id="record-clock">${esc(clock)}</time>
      ${button(paused?'继续':'暂停',paused?'play':'pause','pause','','mini-btn',undefined,busy)}
      ${button('停止','rect','stop','','mini-btn primary',undefined,busy)}`}
    ${message ? `<p class="capture-message" role="status">${esc(message)}</p>` : ''}
  </div>`;
}

function ball(snapshot) {
  const controls = snapshot.targeted ? `<strong>松手贴到桌面</strong>` :
    snapshot.countdown ? `<strong class="chip mono">${snapshot.countdown} s</strong>${button('取消','close','cancel','','mini-btn')}` :
    snapshot.expanded ? [['截图','crop'],['贴图','pin'],['延时截图','clock'],['快捷面板','bolt']]
      .map(([label, icon]) => button(label, icon, '', '', 'icon-btn mini-btn ghost')).join('') : '';
  const handle = `<button class="ball" aria-label="桌面悬浮球" aria-pressed="${snapshot.pressed}">${i('focus')}</button>`;
  const actions = controls ? `<div class="capture-ball-actions">${controls}</div>` : '';
  return `<div class="capture-ball-shelf">${snapshot.left ? actions + handle : handle + actions}</div>`;
}

let surface;
let previousMarkup = '';
let previousTab;
function ocr(snapshot) {
  return status(snapshot.lineCount ? `识别结果 · ${snapshot.lineCount} 行` : '识别未完成',
    button('复制所选','copy','copySelection','','mini-btn',undefined,!snapshot.hasSelection) +
    button('复制全文','copy','copyAll','','mini-btn primary',undefined,!snapshot.lineCount) +
    button('收藏','star','favorite','','icon-btn',undefined,!snapshot.lineCount));
}

const playbackFields = [['durationPosition','播放位置'],['clipStart','裁剪起点'],['clipEnd','裁剪终点']];
const duration = (seconds, precise = false) => {
  const ticks = Math.max(0, Math.round(seconds * 100));
  const whole = precise ? Math.floor(ticks / 100) : Math.max(0, Math.floor(seconds));
  const time = `${String(Math.floor(whole / 60)).padStart(2, '0')}:${String(whole % 60).padStart(2, '0')}`;
  const hundredths = ticks % 100;
  return precise && hundredths ? time + '.' + String(hundredths).padStart(2, '0') : time;
};

function playback(snapshot) {
  const unavailable = snapshot.duration < 0.01;
  return `<div class="replay-controls">
    <div class="timeline">
      <div class="actions">${button(snapshot.playing?'暂停':'播放',snapshot.playing?'pause':'play','play','','mini-btn',undefined,unavailable)}
        <span class="mono"><span id="play-clock"></span> / ${duration(snapshot.duration)}</span></div>
      ${playbackFields.map(([field,label]) => `<label>${label}<input type="range" aria-label="${label}" min="0" max="${snapshot.duration}" step="0.01" data-playback-field="${field}" ${unavailable?'disabled':''}><output data-time="${field}"></output></label>`).join('')}
    </div>
    ${status(snapshot.message?`<span class="ellipsis" role="status">${esc(snapshot.message)}</span>`:'',select('导出格式','format',[['mp4','MP4'],['gif','GIF'],['webp','WebP']],snapshot.format)+
      (snapshot.hasExport?button('收藏导出文件','star','favorite','','mini-btn'):'')+
      button(snapshot.exporting?'正在导出…':'导出…','drop','export','','mini-btn primary',undefined,unavailable||snapshot.exporting))}
  </div>`;
}

function annotation(snapshot) {
  const tabs = [['tools','工具栏','grid'],['style','默认样式','sliders'],['behavior','行为','settings']];
  const icons = { rectangle:'rect',ellipse:'ellipse',arrow:'arrow',line:'arrow',pencil:'pen',highlight:'pen',
    text:'text',number:'file',mosaic:'focus',autoMosaic:'spark',eraser:'refresh',spotlight:'focus',magnifier:'search',watermark:'shield' };
  let rows;
  if (snapshot.tab === 'tools') {
    rows = snapshot.tools.map(tool => formRow(`${i(icons[tool.id])} ${esc(tool.label)}`,
      toggleInput('tool:' + tool.id, tool.enabled, tool.label))).join('');
  } else if (snapshot.tab === 'style') {
    const palette = snapshot.colors.map((color, index) =>
      `<button class="swatch" type="button" style="background:${esc(color)}" data-act="color" data-value="${index}" aria-label="颜色 ${esc(color)}" aria-pressed="${snapshot.color === index}"></button>`).join('');
    rows = formRow('矩形颜色', `<div class="actions">${palette}</div>`)
      + formRow('矩形线宽', `<label class="actions">${sliderInput('width',snapshot.width,'矩形线宽',1,120)}<output>${snapshot.width}</output></label>`)
      + formRow('矩形线型', select('矩形线型','line',snapshot.lineStyles.map(style => [style.id,style.label]),String(snapshot.line)));
  } else {
    rows = [['scrollAdjusts','用滚轮调整标注'],['allowOutside','标注可以延伸至选区外'],
      ['rememberScreenshotTool','截图记住上次工具'],['rememberPinTool','贴图记住上次工具']]
      .map(([key,label]) => formRow(label,toggleInput(key,snapshot[key],label))).join('');
  }
  return `<div class="window set-window">
    ${windowBar('截图标注设置','sliders',button('高级设置…','settings','advanced','','mini-btn'))}
    <div class="settings-grid"><aside class="rail">${tabs.map(([id,label,icon]) =>
      `<button data-act="tab" data-value="${id}" aria-pressed="${snapshot.tab === id}">${i(icon)}${label}</button>`).join('')}</aside>
      <section class="form-area"><h3>${tabs.find(([id]) => snapshot.tab === id)[1]}</h3>
      <div class="setting-group">${rows}</div><div class="actions">
      ${button('恢复默认','refresh','reset','','mini-btn')}${button('完成','check','done','','mini-btn primary')}</div></section>
    </div>
  </div>`;
}

function pin(snapshot) {
  const context = snapshot.controls ? `<div class="pin-context">
    ${snapshot.kind === 'image' ? button('标注','pen','mark','','mini-btn',snapshot.annotating) : ''}
    ${snapshot.kind === 'file' ? button('打开','files','open','','mini-btn') : button('复制','copy','copy','','mini-btn')}
    ${button(snapshot.locked?'解锁':'锁定','shield','lock','','mini-btn',snapshot.locked)}
    ${button('鼠标穿透','mouse','pass','','mini-btn',snapshot.passesMouse)}
  </div>` : '';
  return `<div class="pin">
    <div class="titlebar"><h2>${i('pin')} 桌面贴图</h2><div class="space"></div>
      ${button('贴图菜单','more','controls','','icon-btn',snapshot.controls)}
      ${button('关闭','close','close','','icon-btn ghost')}</div>
    <div class="pin-body"></div>
    <footer>${context}
      ${status(snapshot.passesMouse?'鼠标穿透已开启 · 可从菜单栏解除':'⌘ 滚轮调透明度',
        `<label class="actions">${sliderInput('opacity',snapshot.opacity,'贴图透明度',20,100)}<output>${snapshot.opacity}%</output></label>`)}
    </footer>
  </div>`;
}

const toolbar = () => '<div class="capture-tools" aria-hidden="true"></div>';

const renderers = { drop, recording, ball, ocr, playback, annotation, pin, toolbar };

window.ZaFeCapture = {
  boot(name) {
    surface = name;
    document.documentElement.classList.add('capture-runtime', 'capture-' + name);
    if (name === 'annotation') document.documentElement.classList.add('native-window', 'settings-mode');
    const bridge = window.webkit?.messageHandlers?.zafeCapture;
    if (!bridge) return;
    document.addEventListener('click', event => {
      const control = event.target.closest('button[data-act]');
      if (control && !control.disabled) bridge.postMessage({ action: control.dataset.act, value: control.dataset.value || '' });
    });
    document.addEventListener('change', event => {
      const control = event.target;
      if (control.dataset.field) bridge.postMessage({
        action: control.dataset.field, value: control.type === 'checkbox' ? String(control.checked) : control.value
      });
    });
    document.addEventListener('input', event => {
      const field = event.target.dataset.playbackField;
      if (!field) return;
      document.querySelector(`[data-time="${field}"]`).textContent = duration(Number(event.target.value), field !== 'durationPosition');
      bridge.postMessage({ action: field, value: event.target.value });
    });
  },
  update(snapshot) {
    const render = renderers[surface];
    if (!render) return false;
    document.documentElement.dataset.theme = snapshot.theme;
    const markup = render({ ...snapshot, clock: '' });
    if (markup !== previousMarkup) {
      const scrollTop = previousTab === snapshot.tab ? document.querySelector('.form-area')?.scrollTop : 0;
      const active = document.activeElement;
      const field = active?.dataset.field;
      const action = active?.dataset.act;
      const value = active?.dataset.value || '';
      document.getElementById('app').innerHTML = markup;
      const form = document.querySelector('.form-area');
      if (form && scrollTop) form.scrollTop = scrollTop;
      if (field || action) {
        const selector = field ? `[data-field="${CSS.escape(field)}"]`
          : `[data-act="${CSS.escape(action)}"][data-value="${CSS.escape(value)}"]`;
        document.querySelector(selector)?.focus({ preventScroll: true });
      }
      previousMarkup = markup;
      previousTab = snapshot.tab;
    }
    const clock = document.getElementById('record-clock');
    if (clock) clock.textContent = snapshot.clock;
    if (surface === 'playback') {
      document.getElementById('play-clock').textContent = duration(snapshot.durationPosition);
      for (const [field] of playbackFields) {
        const slider = document.querySelector(`[data-playback-field="${field}"]`);
        if (!slider.matches(':active')) slider.value = snapshot[field];
        document.querySelector(`[data-time="${field}"]`).textContent = duration(Number(slider.value), field !== 'durationPosition');
      }
    }
    return true;
  }
};
})();
