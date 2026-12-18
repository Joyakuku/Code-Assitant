'use strict';
(() => {
  let started = false;
  const target = document.querySelector('main');
  function load(path, style = false) {
    return new Promise((resolve, reject) => {
      const element = document.createElement(style ? 'link' : 'script');
      if (style) { element.rel = 'stylesheet'; element.href = path; }
      else element.src = path;
      element.onload = resolve;
      element.onerror = reject;
      document.head.append(element);
    });
  }
  function fit(content, diagram) {
    const control = document.getElementById('size');
    const {width, height} = content.getBoundingClientRect();
    let original = null;
    function layout() {
      const available = Math.max(1, document.documentElement.clientWidth - 48);
      const scale = Math.min(1, available / width, diagram ? Math.max(1, innerHeight - 40) / height : 1);
      const adjustable = scale < 0.99;
      control.hidden = !adjustable;
      target.classList.toggle('adjustable', adjustable);
      // Start fitted for small overflows. A very wide equation remains
      // readable at its natural size, with full horizontal scrolling.
      const fitted = diagram ? Math.min(scale, Math.max(1, innerHeight - 112) / height) : scale;
      const full = original ?? (fitted < 0.72);
      content.style.zoom = adjustable && !full ? String(fitted) : '1';
      control.textContent = full ? '适应窗口' : '原始大小';
      control.onclick = () => { original = !full; layout(); document.getElementById('viewport').scrollLeft = 0; window.scrollTo(0, 0); };
    }
    window.addEventListener('resize', layout);
    layout();
  }
  async function render(kind, source, size) {
    if (kind === 'math') {
      await Promise.all([load('/vendor/katex/katex.min.css', true), load('/vendor/katex/katex.min.js')]);
      target.style.fontSize = size + 'px';
      katex.render(source, target, {displayMode:true, trust:false, throwOnError:true, strict:'error',
        maxExpand:300, maxSize:20, output:'htmlAndMathml'});
      if (target.querySelector('.katex-error, .merror, a, img, iframe') ||
          target.childElementCount !== 1 || target.querySelectorAll('*').length > 10000) throw Error();
      // Request layout before waiting, otherwise fonts.ready may still
      // refer to the initial, empty document's font set.
      target.getBoundingClientRect();
      await document.fonts.ready;
      const fonts = Array.from(document.fonts).filter(face => face.family.startsWith('KaTeX_'));
      if (!fonts.some(face => face.status === 'loaded') || fonts.some(face => face.status === 'error')) throw Error();
    } else {
      await load('/mermaid-renderer.js');
      const theme = document.documentElement.classList.contains('dark') ? 'dark' : 'default';
      const result = await BridgeMermaidRenderer.render(source, {theme});
      document.querySelector('iframe')?.remove();
      if (result.width * result.height > 12000000) throw Error();
      const image = new Image();
      image.alt = 'Mermaid 图表';
      image.src = result.url;
      await image.decode();
      target.replaceChildren(image);
    }
    if (target.scrollWidth > 20000 || target.scrollHeight > 20000) throw Error();
    fit(target.firstElementChild, kind === 'mermaid');
    document.title = 'preview-ready';
  }
  window.startPreview = (kind, source, size, dark = matchMedia('(prefers-color-scheme: dark)').matches) => {
    if (started || typeof dark !== 'boolean' || !['math','mermaid'].includes(kind) || typeof source !== 'string' || !source.trim() ||
        source.length > (kind === 'math' ? 4096 : 16384) || !Number.isFinite(size) || size < 10 || size > 80) return false;
    started = true;
    document.documentElement.classList.toggle('dark', dark);
    document.getElementById('size').style.fontSize = Math.max(16, Math.min(32, size * 16 / 17)) + 'px';
    render(kind, source, size).catch(() => {
      target.replaceChildren();
      document.querySelector('iframe')?.remove();
      document.title = 'preview-failed';
    });
    return true;
  };
})();
