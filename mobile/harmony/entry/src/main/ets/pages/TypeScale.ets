// ArkUI numeric type sizes use fp. Shared spacing and radii use vp.
export class TypeScale {
  static readonly caption: number = 13;
  static readonly icon: number = 20;
  static readonly sendIcon: number = 22;
  static readonly inlineIcon: number = 16;
  static readonly compactLine: string = '24fp';
  static readonly bodyLine: string = '25fp';
  static readonly titleLine: string = '32fp';
  static readonly sectionLine: string = '28fp';
  static readonly captionLine: string = '20fp';
  static readonly headerLine: string = '28fp';
  static readonly note: number = 14;
  static readonly body: number = 16;
  static readonly reading: number = 17;
  static readonly section: number = 20;
  static readonly conversationTitle: number = 18;
  static readonly brand: number = 28;
  static readonly title: number = 24;
  static readonly readingLine: string = '28fp';
  static readonly noteLine: string = '22fp';
  static readonly bodyWeight: FontWeight = FontWeight.Medium;
}

export class PageMetrics {
  static readonly railIcon: number = 16;
  static readonly railGap: number = 8;
  static readonly paragraph: number = 12;
  static readonly mark: number = 68;
  static readonly bar: number = 56;
  static readonly touch: number = 48;
  static readonly small: number = 4;
  static readonly bubble: number = 18;
  static readonly shortReadingHeight: number = 560;
  static readonly editorRest: number = 102;
  static readonly composerTop: number = 4;
  static readonly composerBottom: number = 7;
  static readonly composerBorder: number = 1;

  // Match the empty editor, action row and card insets before verification.
  static composerRest(shortViewport: boolean): number {
    return (shortViewport ? PageMetrics.touch : PageMetrics.editorRest) + PageMetrics.touch +
      PageMetrics.composerTop + PageMetrics.composerBottom + 2 * PageMetrics.composerBorder;
  }
  static readonly editorLimit: number = 160;
  static readonly pair: number = 8;
  static readonly control: number = 12;
  static readonly group: number = 16;
  static readonly inset: number = 24;
  static readonly corner: number = 12;
  static readonly form: number = 560;
  static readonly roster: number = 640;
  static readonly column: number = 800;
}
