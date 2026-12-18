import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';

// One renderer per explicit preview. Neither variant can request the
// workspace, the offline archive, an arbitrary resource or the other engine.
export class ReadingShell {
  static readonly ORIGIN: string = 'https://reading-preview.invalid';
  static readonly PAGE: string = ReadingShell.ORIGIN + '/preview.html';
  static readonly FRAME: string = ReadingShell.ORIGIN + '/mermaid-render-shell';
  private context: common.Context;
  private diagram: boolean;
  private fonts: Record<string, string> = {};
  constructor(context: common.Context, diagram: boolean) {
    this.context = context; this.diagram = diagram;
    if (diagram) { return; }
    try {
      const data = context.resourceManager.getRawFileContentSync('generated/reading-fonts.json');
      const manifest = JSON.parse(util.TextDecoder.create('utf-8').decodeToString(data)) as Record<string, string>;
      for (const key of Object.keys(manifest)) {
        if (/^vendor\/katex\/fonts\/KaTeX_[a-zA-Z0-9_-]+\.woff2\?v=[a-f0-9]{64}$/.test(key) &&
            key.split('?')[0] === 'vendor/katex/fonts/' + manifest[key]) { this.fonts[key] = manifest[key]; }
      }
    } catch { /* Missing fonts must not open an alternate origin. */ }
  }
  private asset(url: string): string {
    if (!url.startsWith(ReadingShell.ORIGIN + '/')) { return ''; }
    const name = url.slice(ReadingShell.ORIGIN.length + 1);
    if (name === 'preview.html' || name === 'preview.js') { return 'reading/' + name; }
    if (this.diagram) {
      if (url === ReadingShell.FRAME) { return 'generated/mermaid-render-shell.html'; }
      if (!['mermaid-renderer.js', 'mermaid-render-frame.js', 'vendor/mermaid/mermaid.min.js'].includes(name)) { return ''; }
    } else if (!['vendor/katex/katex.min.js', 'vendor/katex/katex.min.css'].includes(name)) {
      return name.startsWith('vendor/katex/fonts/') && this.fonts[name] ?
        'generated/preview/vendor/katex/fonts/' + this.fonts[name] : '';
    }
    return 'generated/preview/' + name;
  }
  navigation(url: string, main: boolean): boolean {
    return main ? url === ReadingShell.PAGE : this.diagram && url === ReadingShell.FRAME;
  }
  response(url: string, method: string): WebResourceResponse {
    const response = new WebResourceResponse();
    const file = method === 'GET' ? this.asset(url) : '';
    let data = new Uint8Array();
    try { if (file) { data = this.context.resourceManager.getRawFileContentSync(file); } } catch { /* deny */ }
    const frame = url === ReadingShell.FRAME;
    const policy = frame ?
      "sandbox allow-scripts; default-src 'none'; script-src " + ReadingShell.ORIGIN +
        "; style-src 'unsafe-inline'; img-src data:; connect-src 'none'; frame-ancestors 'self'; base-uri 'none'; form-action 'none'" :
      "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; " +
        (this.diagram ? "frame-src " + ReadingShell.FRAME + "; img-src data:" : "font-src 'self'");
    response.setResponseCode(data.length ? 200 : 403); response.setReasonMessage(data.length ? 'OK' : 'Forbidden');
    response.setResponseEncoding('utf-8');
    response.setResponseMimeType(file.endsWith('.js') ? 'application/javascript' : file.endsWith('.css') ?
      'text/css' : file.endsWith('.woff2') ? 'font/woff2' : 'text/html');
    response.setResponseHeader([
      { headerKey: 'Cache-Control', headerValue: 'no-store' },
      { headerKey: 'X-Content-Type-Options', headerValue: 'nosniff' },
      { headerKey: 'Referrer-Policy', headerValue: 'no-referrer' },
      { headerKey: 'Content-Security-Policy', headerValue: policy }
    ]);
    response.setResponseData(data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength));
    return response;
  }
}
