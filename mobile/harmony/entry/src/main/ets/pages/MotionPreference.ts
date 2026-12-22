import accessibility from '@ohos.accessibility';

// API 21 has no declaration for this API 23 preference. TypeScript can
// check an optional runtime method without treating an ArkTS namespace as a value.
interface AnimationSettings {
  isAnimationReduceEnabledSync?: () => boolean;
}

export function animationReduction(): boolean {
  const settings = accessibility as AnimationSettings;
  return settings.isAnimationReduceEnabledSync?.() ?? true;
}
