// Window-local vp. Positive opens sessions, negative opens the project.
// The system owns the outside strip. Content can decline participation by
// consuming TouchType.Down before it bubbles to the workspace.
export class RailGesture {
  static readonly distance: number = 12;
  static readonly systemInset: number = 20;
  static readonly band: number = 48;

  static side(x: number, width: number, dx: number, dy: number, age: number,
    left: number, right: number, project: boolean, interrupted: number): number {
    if (!(width > 0 && x >= RailGesture.systemInset && x <= width - RailGesture.systemInset &&
      age >= 0 && age < 360 && Math.abs(dx) >= RailGesture.distance && Math.abs(dx) > 1.5 * Math.abs(dy))) {
      return 0;
    }
    const edge = Math.min(width / 3, RailGesture.systemInset + RailGesture.band);
    // An opposite edge flick may switch sides even while a close is settling.
    if (dx > 0 && x <= edge && !left) { return 1; }
    if (dx < 0 && x >= width - edge && !right && project) { return -1; }
    if (interrupted) { return interrupted; }
    if (left && x <= left && dx < 0) { return 1; }
    if (right && x >= width - right && dx > 0) { return -1; }
    return 0;
  }

  static position(from: number, side: number, offset: number, width: number): number {
    return width > 0 ? Math.min(1, Math.max(0, from + side * offset / width)) : from;
  }

  static finish(progress: number, side: number, velocity: number): boolean {
    // A fast reversal wins over distance. A stationary release is decided
    // only by the visible fraction, regardless of where the drag started.
    const speed = side * velocity;
    if (Math.abs(speed) >= 680) { return speed > 0; }
    return progress >= 0.5;
  }
}
