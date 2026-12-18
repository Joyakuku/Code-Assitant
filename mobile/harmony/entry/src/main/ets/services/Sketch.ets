export class InkPoint {
  x: number; y: number; width: number;
  constructor(x: number, y: number, width: number) { this.x = x; this.y = y; this.width = width; }
}
export class Stroke {
  points: InkPoint[] = [];
  color: string; clear: boolean;
  constructor(color: string, clear: boolean = false) { this.color = color; this.clear = clear; }
}

// Only the view transform changes on resize. All committed points are in image pixels.
export class Sketch {
  // Retain original compressed pixels only while editing an interrupted
  // question. A PixelMap belongs to the mounted canvas and is never shared.
  underlay: ArrayBuffer | null = null;
  width: number = 1600;
  height: number = 2000;
  scale: number = 1;
  left: number = 0;
  top: number = 0;
  fitScale: number = 1;
  strokes: Stroke[] = [];
  undone: Stroke[] = [];
  pending: Stroke | null = null;
  count: number = 0;
  fit(w: number, h: number): void {
    this.scale = this.fitScale = Math.max(0.001, Math.min(w / this.width, h / this.height));
    this.left = (w - this.width * this.scale) / 2;
    this.top = (h - this.height * this.scale) / 2;
    this.pending = null;
  }
  pinch(oldX: number, oldY: number, x: number, y: number, factor: number): void {
    this.pending = null;
    const next = Math.min(this.fitScale * 12, Math.max(this.fitScale * 0.5, this.scale * factor));
    this.left = x - (oldX - this.left) * next / this.scale;
    this.top = y - (oldY - this.top) * next / this.scale;
    this.scale = next;
  }
  add(x: number, y: number, width: number, pressure: number): boolean {
    const points = this.pending?.points;
    if (!points || this.count + points.length >= 80000) { return false; }
    const last = points[points.length - 1];
    const target = width * (pressure > 0 ? 0.35 + Math.sqrt(Math.min(1, pressure)) * 1.4 : 1);
    points.push(new InkPoint((x - this.left) / this.scale, (y - this.top) / this.scale,
      last && pressure > 0 ? last.width * 0.65 + target * 0.35 : target));
    return true;
  }
  commit(): void {
    const line = this.pending;
    if (line && (line.points.length || line.clear)) {
      this.count += line.points.length; this.strokes.push(line); this.undone = [];
    }
    this.pending = null;
  }
  undo(redo: boolean): void {
    const line = (redo ? this.undone : this.strokes).pop();
    if (line) {
      this.count += (redo ? 1 : -1) * line.points.length;
      (redo ? this.strokes : this.undone).push(line);
    }
  }
}
