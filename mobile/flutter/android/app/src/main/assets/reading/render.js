'use strict';
function resource(src, style = false) {
  return new Promise((resolve, reject) => {
    const node = document.createElement(style ? 'link' : 'script');
    if (style) { node.rel = 'stylesheet'; node.href = src; }
    else node.src = src;
    node.onload = resolve;
    node.onerror = reject;
    document.head.append(node);
  });
}
window.showReading = async (source, diagram, dark, size) => {
  const root = document.querySelector('main');
  document.body.classList.toggle('dark', dark);
  try {
    if (diagram) {
      await resource('/mermaid-renderer.js');
      const result = await BridgeMermaidRenderer.render(source, {theme:dark ? 'dark' : 'default'});
      document.querySelector('iframe').remove();
      if (result.width * result.height > 12000000) throw Error();
      const image = new Image();
      image.alt = 'Mermaid 图表';
      image.src = result.url;
      await image.decode();
      root.append(image);
    } else {
      await Promise.all([resource('/vendor/katex/katex.min.js'),resource('/vendor/katex/katex.min.css',true)]);
      root.style.fontSize = size+'px';
      katex.render(source, root, {displayMode:true,trust:false,strict:'error',throwOnError:true,
        maxExpand:300,maxSize:20,output:'htmlAndMathml'});
      if (root.querySelector('a,img,iframe,.katex-error,.merror') || root.querySelectorAll('*').length > 10000) throw Error();
      root.getBoundingClientRect();
      await document.fonts.ready;
      if (!Array.from(document.fonts).some(f => f.family.startsWith('KaTeX_') && f.status==='loaded')) throw Error();
    }
    const content = root.firstElementChild;
    const rect = content.getBoundingClientRect();
    if (!rect.width || !rect.height || rect.width>20000 || rect.height>20000) throw Error();
    const fit = () => {
      const ratio = Math.min(1, (document.documentElement.clientWidth-40)/rect.width);
      content.style.zoom = String(diagram ? ratio : Math.max(.8, ratio));
    };
    fit();
    window.addEventListener('resize', fit);
    document.title='ready';
  } catch (_) {
    document.title='failed';
  }
};
