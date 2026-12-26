import { GatewayUrl } from './GatewayUrl';

/** Every asynchronous native result is bound to the current document. */
export class DocumentGuard {
  base: string = '';
  generation: number = 0;
  foreground: boolean = true;

  navigate(base: string): number {
    return this.replace(GatewayUrl.origin(base));
  }
  protected replace(base: string): number {
    this.base = base;
    return ++this.generation;
  }
  accepts(url: string, current: string, generation: number = this.generation): boolean {
    return this.foreground && generation === this.generation && !!this.base &&
      GatewayUrl.sameOrigin(url, this.base) && GatewayUrl.sameOrigin(current, this.base);
  }
}
