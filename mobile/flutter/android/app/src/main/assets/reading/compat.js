'use strict';
// WebView 83 on Android 11 lacks these helpers. Limit compatibility code
// to the sandboxed renderer, and refuse unsupported values.
if (!Object.hasOwn) Object.hasOwn = (object, key) =>
  Object.prototype.hasOwnProperty.call(object, key);
if (!String.prototype.replaceAll) Object.defineProperty(String.prototype,'replaceAll',{
  value:function(pattern, replacement) {
    if (pattern instanceof RegExp) {
      if (!pattern.global) throw new TypeError();
      return this.replace(pattern,replacement);
    }
    const literal = String(pattern).replace(/[.*+?^\x24{}()|[\]\\]/g,'\\$&');
    return this.replace(new RegExp(literal,'g'),replacement);
  },writable:true,configurable:true
});
if (!window.structuredClone) window.structuredClone = function clone(value, seen = new Map()) {
  if (typeof value === 'function' || typeof value === 'symbol') throw new TypeError();
  if (value === null || typeof value !== 'object') return value;
  if (seen.has(value)) return seen.get(value);
  if (!Array.isArray(value) && Object.getPrototypeOf(value)!==Object.prototype &&
      Object.getPrototypeOf(value)!==null) throw new TypeError();
  const result = Array.isArray(value) ? [] : {};
  seen.set(value,result);
  for (const key of Object.keys(value)) Object.defineProperty(result,key,{
    value:clone(value[key],seen),enumerable:true,writable:true,configurable:true
  });
  return result;
};
