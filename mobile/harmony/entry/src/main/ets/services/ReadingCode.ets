// Only style complete tokens. The original source remains authoritative for
// copying and selection. Avoid building thousands of ArkUI nodes for a paste.
export class CodePart {
  text: string;
  kind: string;
  constructor(text: string, kind: string = '') { this.text = text; this.kind = kind; }
}

export function languageName(label: string): string {
  const names: Record<string, string> = { 'ts': 'TypeScript', 'typescript': 'TypeScript', 'js': 'JavaScript',
    'javascript': 'JavaScript', 'tsx': 'TSX', 'jsx': 'JSX', 'ets': 'ArkTS', 'arkts': 'ArkTS', 'json': 'JSON' };
  const key = label.trim().toLowerCase();
  return Object.keys(names).includes(key) ? names[key] : label || '代码';
}

export function codeParts(source: string, label: string): CodePart[] {
  const language = languageName(label);
  if (source.length > 12288 || !['TypeScript', 'JavaScript', 'ArkTS', 'TSX', 'JSX', 'JSON'].includes(language)) {
    return [new CodePart(source)];
  }
  const tokens = /\/\/[^\n]*|\/\*[\s\S]*?\*\/|"(?:[^"\\\r\n]|\\.)*"|'(?:[^'\\\r\n]|\\.)*'|\x60(?:[^\x60\\]|\\[\s\S])*\x60|[A-Za-z_$][\w$]*|\b\d+(?:\.\d+)?\b|=>|={1,3}/g;
  const result: CodePart[] = [];
  let end = 0, declaration = false;
  let match = tokens.exec(source);
  while (match) {
    const value = match[0];
    let kind = '';
    if (value.startsWith('/')) { kind = 'comment'; }
    else if (['"', "'", '\x60'].includes(value[0])) { kind = 'string'; }
    else if (/^(?:const|let|var|class|extends|interface|struct|type|function|async|await|import|from|export|default|if|else|return|throw|try|catch|for|of|while|new|in|as|readonly|public|private|static|=+|=>)$/.test(value)) {
      kind = 'keyword';
    } else if (declaration || /^(?:\d|true$|false$|null$|undefined$|number$|string$|boolean$|void$)/.test(value)) {
      kind = 'value';
    }
    declaration = /^(?:const|let|var|class|interface|type|struct|function)$/.test(value);
    if (kind) {
      if (match.index > end) { result.push(new CodePart(source.slice(end, match.index))); }
      result.push(new CodePart(value, kind));
      if (result.length > 240) { return [new CodePart(source)]; }
      end = tokens.lastIndex;
    }
    match = tokens.exec(source);
  }
  if (end < source.length || !result.length) { result.push(new CodePart(source.slice(end))); }
  return result;
}
