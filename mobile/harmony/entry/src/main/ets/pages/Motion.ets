import { reducedMotion } from './MessageArrival';

// Only presentation depends on these timings. Business actions never wait for animation.
export class Motion {
  static readonly press: number = 100;
  static readonly selection: number = 160;
  static readonly reveal: number = 220;
  static readonly page: number = 260;
  static readonly cover: number = 370;
  static readonly pressed: number = 0.975;
  static readonly glide: string = 'cubic-bezier(0.18, 0.84, 0.26, 1)';
  static rail(distance: number, velocity: number = 0): number {
    return Math.round(Math.max(120, 165 + Math.min(1, Math.abs(distance)) * 175 - Math.min(95, Math.abs(velocity) / 14)));
  }
  static timing(ms: number): AnimateParam {
    if (reducedMotion()) { return { duration: 0 }; }
    return { duration: ms, curve: Curve.EaseOut, expectedFrameRateRange: { min: 60, max: 120, expected: 120 } };
  }
  static enter(ms: number, x: number = 0, y: number = 0): TransitionEffect {
    const fade = TransitionEffect.opacity(0);
    if (reducedMotion()) { return fade.animation({ duration: 0 }); }
    return fade.combine(TransitionEffect.translate({ x: x, y: y })).animation(Motion.timing(ms));
  }
  static pop(y: number): TransitionEffect {
    if (reducedMotion()) { return TransitionEffect.opacity(0).animation({ duration: 0 }); }
    return TransitionEffect.opacity(0).combine(TransitionEffect.scale({ x: 0.95, y: 0.95,
      centerX: '12%', centerY: Math.max(0, y) })).animation(Motion.timing(Motion.reveal));
  }
}
