import { common } from '@kit.AbilityKit';

// This origin never resolves over the network. Only the five bundled files
// below can be requested, even by the top-level document.
export class TerminalShell {
  static readonly ORIGIN: string = 'https://terminal-screen.invalid';
  static readonly PAGE: string = TerminalShell.ORIGIN + '/screen.html';
  private context: common.Context;
  constructor(context: common.Context) { this.context = context; }
  static asset(url: string): string {
    if (!url.startsWith(TerminalShell.ORIGIN + '/')) { return ''; }
    const file = url.slice(TerminalShell.ORIGIN.length + 1);
    if (['screen.html', 'screen.js'].includes(file)) { return 'terminal/' + file; }
    if (['xterm.js', 'xterm.css', 'addon-fit.js'].includes(file)) { return 'generated/terminal/' + file; }
    return '';
  }
  response(url: string, method: string): WebResourceResponse {
    const response = new WebResourceResponse();
    const file = method === 'GET' ? TerminalShell.asset(url) : '';
    let data = new Uint8Array();
    try { if (file) { data = this.context.resourceManager.getRawFileContentSync(file); } } catch { /* deny */ }
    response.setResponseCode(data.length ? 200 : 403); response.setReasonMessage(data.length ? 'OK' : 'Forbidden');
    response.setResponseEncoding('utf-8');
    response.setResponseMimeType(file.endsWith('.js') ? 'application/javascript' :
      file.endsWith('.css') ? 'text/css' : 'text/html');
    response.setResponseHeader([
      { headerKey: 'Cache-Control', headerValue: 'no-store' },
      { headerKey: 'X-Content-Type-Options', headerValue: 'nosniff' },
      { headerKey: 'Content-Security-Policy', headerValue: "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'" }
    ]);
    response.setResponseData(data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength));
    return response;
  }
}
