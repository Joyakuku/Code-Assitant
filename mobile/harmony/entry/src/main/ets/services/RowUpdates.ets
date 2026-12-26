// Mutate the exposed data before each LazyForEach notification. Only
// structural edits use this path. Equal-key refreshes stay linear.
export function patchRows<T>(current: T[], next: T[], listeners: DataChangeListener[],
  keys: string[], targets: string[], changed: boolean[], replaceSlots: boolean = false): void {
  if (!listeners.length) { return; }
  const wanted = new Set<string>(targets);
  const old = new Set<string>(keys);
  const shared = keys.filter((key: string) => wanted.has(key));
  const order = targets.filter((key: string) => old.has(key));
  // Unknown identity or a disjoint window is a genuine replacement.
  if (!shared.length || old.size !== keys.length || wanted.size !== targets.length ||
      keys.includes('') || targets.includes('') || !listeners.every((l: DataChangeListener) =>
      !!l.onDataDelete && !!l.onDataAdd && !!l.onDataChange)) {
    current.splice(0, current.length);
    for (const row of next) { current.push(row); }
    listeners.forEach((l: DataChangeListener) => l.onDataReloaded());
    return;
  }
  // A storage/desktop handoff can replace the identity in a slot while
  // leaving every shared row at the same index. Never publish a transient
  // shorter list. A replacement receives a fresh LazyForEach key and owner.
  if (replaceSlots && keys.length <= targets.length && keys.every((key: string, i: number) =>
    key === targets[i] || (!wanted.has(key) && !old.has(targets[i])))) {
    for (let i = 0; i < keys.length; i++) {
      current[i] = next[i];
      if (changed[i] || keys[i] !== targets[i]) { listeners.forEach((l: DataChangeListener) => l.onDataChange(i)); }
    }
    for (let i = keys.length; i < targets.length; i++) {
      current.push(next[i]);
      listeners.forEach((l: DataChangeListener) => l.onDataAdd(i));
    }
    return;
  }
  // Retain a longest increasing subsequence. ArkUI's single-item move
  // notification exchanges two items, not an arbitrary range rotation.
  const positions = new Map<string, number>();
  for (let i = 0; i < order.length; i++) { positions.set(order[i], i); }
  const tails: number[] = [], links: number[] = [];
  for (let i = 0; i < shared.length; i++) {
    const pos = positions.get(shared[i])!;
    let lo = 0, hi = tails.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (positions.get(shared[tails[mid]])! < pos) { lo = mid + 1; } else { hi = mid; }
    }
    links.push(lo ? tails[lo - 1] : -1); tails[lo] = i;
  }
  const retain = new Set<string>();
  for (let i = tails[tails.length - 1]; i >= 0; i = links[i]) { retain.add(shared[i]); }
  // A head insertion can move the entire reading window while process
  // keys change between stable messages. Pair only equal, closed gaps in
  // unchanged shared order. Both cursors advance across disjoint ranges.
  if (replaceSlots && retain.size === shared.length && shared.length > 1 &&
      shared.length < keys.length && shared.length < targets.length) {
    let prior = 0, fresh = 0;
    for (const boundary of shared) {
      const end = keys.indexOf(boundary, prior), nextEnd = targets.indexOf(boundary, fresh);
      if (prior > 0 && end - prior === nextEnd - fresh) {
        for (let offset = 0; offset < end - prior; offset++) {
          retain.add(keys[prior + offset]);
          retain.add(targets[fresh + offset]);
        }
      }
      prior = end + 1; fresh = nextEnd + 1;
    }
  }
  for (let i = keys.length - 1; i >= 0; i--) {
    if (retain.has(keys[i])) { continue; }
    current.splice(i, 1);
    listeners.forEach((l: DataChangeListener) => l.onDataDelete(i));
  }
  for (let i = 0; i < next.length; i++) {
    if (!retain.has(targets[i])) {
      current.splice(i, 0, next[i]);
      listeners.forEach((l: DataChangeListener) => l.onDataAdd(i));
    } else {
      current[i] = next[i];
      if (changed[i] || (replaceSlots && !old.has(targets[i]))) {
        listeners.forEach((l: DataChangeListener) => l.onDataChange(i));
      }
    }
  }
}
