/* Fixture data used outside Swift live snapshots (design reference and previews). */
(() => {
'use strict';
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

window.ZaFeFixtures = { records, sample, ocrSource };
})();
