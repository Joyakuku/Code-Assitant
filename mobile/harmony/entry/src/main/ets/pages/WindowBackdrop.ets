// Extend paint only. ArkUI keeps controls and scrolling inside the safe area.
@Builder
export function WindowBackdrop() {
  Column().width('100%').height('100%').backgroundColor($r('app.color.paper'))
    .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT],
      [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
    .hitTestBehavior(HitTestMode.None).accessibilityLevel('no')
}
