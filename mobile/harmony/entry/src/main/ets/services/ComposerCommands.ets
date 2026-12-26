// Exact command tokens only. A path, a prompt containing slashes and an
// unknown extension command must remain usable as ordinary input.
const commandLabels: Record<string, string> = {
  'goal': '管理目标', 'plan': '计划模式', 'default': '默认模式',
  'model': '选择模型', 'reasoning': '思考强度', 'permissions': '对话权限', 'skills': '选择技能',
  'context': '上下文用量', 'compact': '压缩上下文', 'status': '会话详情',
  'rename': '重命名', 'archive': '归档', 'delete': '删除', 'new': '新建对话', 'fork': '创建分支', 'side': '侧聊'
};

export function commandLabel(name: string): string {
  return Object.keys(commandLabels).includes(name) ? commandLabels[name] : '';
}

export function commandName(text: string): string {
  const token = /^\/([a-z]+)(?:\s|$)/i.exec(text);
  const name = token ? token[1].toLowerCase() : '';
  return commandLabel(name) ? name : '';
}

export function commandArgument(text: string): string {
  return commandName(text) ? text.replace(/^\/[a-z]+\s*/i, '') : '';
}

export function commandMatches(text: string, enabled: string[]): string[] {
  if (!/^\/[^\s/]*$/.test(text)) { return []; }
  const query = text.substring(1).toLowerCase();
  return enabled.filter((name: string) => name.includes(query) || commandLabel(name).includes(query));
}

export function goalLabel(status: string): string {
  const labels: Record<string, string> = {
    'active': '进行中', 'paused': '已暂停', 'blocked': '受阻', 'usageLimited': '用量受限',
    'budgetLimited': '预算受限', 'complete': '已完成'
  };
  return Object.keys(labels).includes(status) ? labels[status] : '';
}

export function goalActions(status: string, idle: boolean): string[] {
  if (!status || status === 'complete') { return idle ? ['create'] : []; }
  if (!goalLabel(status)) { return []; }
  const actions: string[] = [];
  if (['active', 'blocked', 'usageLimited', 'budgetLimited'].includes(status)) { actions.push('pause'); }
  if (idle && ['paused', 'usageLimited'].includes(status)) { actions.push('resume'); }
  if (status === 'paused') { actions.push('edit'); }
  actions.push('cancel');
  return actions;
}

export function goalSummary(status: string, objective: string, supported: boolean, pending: boolean): string {
  if (!objective.trim() || !status || status === 'complete' || (!supported && !pending)) { return ''; }
  return goalLabel(status);
}
