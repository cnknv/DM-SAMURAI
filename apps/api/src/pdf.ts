// SPDX-License-Identifier: AGPL-3.0-or-later
// A small page-layout helper over pdf-lib: US Letter pages, wrapped text with bold/italic runs, label/value rows,
// right-aligned amounts, checkboxes, and the HTML subset the paperwork editor saves (p, h2, h3, strong/b, em/i,
// ul, ol, li, br). Standard Helvetica only: characters it can't print become "?".
import { money } from '@dmsamurai/shared/money';
import { PDFDocument, rgb, StandardFonts, type PDFFont, type PDFImage, type PDFPage } from 'pdf-lib';

const W = 612;
const H = 792;
const M = 50;
const INK = rgb(0.08, 0.08, 0.08);
const GREY = rgb(0.42, 0.42, 0.42);

export interface Run { text: string; bold?: boolean; italic?: boolean }
interface Opts { size?: number; x?: number; width?: number; color?: typeof INK; align?: 'left' | 'center' }

/** "1234.5" → "$1,234.50" */
export function usd(amount: string | null | undefined): string {
  const v = money(amount ?? '0');
  const [int, cents] = v.abs().toFixed(2).split('.');
  return `${v.isNegative() ? '-' : ''}$${int!.replace(/\B(?=(\d{3})+(?!\d))/g, ',')}.${cents}`;
}
/** "2026-12-10" → "12/10/2026" */
export const usDate = (d: string | null | undefined) => (d ? `${d.slice(5, 7)}/${d.slice(8, 10)}/${d.slice(0, 4)}` : '');

const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
const decode = (s: string) => s.replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (m, e: string) =>
  e[0] === '#' ? String.fromCodePoint(e[1] === 'x' || e[1] === 'X' ? parseInt(e.slice(2), 16) : Number(e.slice(1))) : ENTITIES[e.toLowerCase()] ?? m);

export class Pdf {
  page!: PDFPage;
  y = 0;
  readonly left = M;
  readonly width = W - 2 * M;
  /** pages printed without a page number (the Buyers Guide hangs in the car's window) */
  readonly unnumbered = new Set<PDFPage>();

  private constructor(readonly doc: PDFDocument, private fonts: Record<'r' | 'b' | 'i' | 'bi', PDFFont>, private chars: Set<number>) {}

  static async create(title: string) {
    const doc = await PDFDocument.create();
    doc.setTitle(title);
    doc.setCreator('DM Samurai');
    doc.setProducer('DM Samurai');
    const [r, b, i, bi] = await Promise.all([StandardFonts.Helvetica, StandardFonts.HelveticaBold, StandardFonts.HelveticaOblique,
      StandardFonts.HelveticaBoldOblique].map((f) => doc.embedFont(f)));
    const pdf = new Pdf(doc, { r: r!, b: b!, i: i!, bi: bi! }, new Set(r!.getCharacterSet()));
    pdf.newPage();
    return pdf;
  }

  newPage() {
    this.page = this.doc.addPage([W, H]);
    this.y = H - M;
  }
  /** a page break if less than `h` points are left */
  ensure(h: number) {
    if (this.y - h < M) this.newPage();
  }
  gap(h: number) {
    this.y -= h;
  }
  private font(r: { bold?: boolean; italic?: boolean }) {
    return this.fonts[r.bold ? (r.italic ? 'bi' : 'b') : r.italic ? 'i' : 'r'];
  }
  private clean(s: string) {
    return [...s.replace(/[ \t]/g, ' ')].map((c) => (c === '\n' || this.chars.has(c.codePointAt(0)!) ? c : '?')).join('');
  }

  /** Wrapped text made of styled runs; "\n" breaks the line. */
  runs(runs: Run[], o: Opts = {}) {
    const size = o.size ?? 10;
    const x0 = o.x ?? M;
    const width = o.width ?? W - M - x0;
    const lead = size * 1.35;
    type Tok = { t: string; font: PDFFont; w: number } | 'br';
    const toks: Tok[] = [];
    for (const r of runs) {
      const font = this.font(r);
      for (const part of this.clean(r.text).split(/(\n|\s+)/)) {
        if (!part) continue;
        if (part === '\n') toks.push('br');
        else {
          const t = /^\s+$/.test(part) ? ' ' : part;
          toks.push({ t, font, w: font.widthOfTextAtSize(t, size) });
        }
      }
    }
    const lines: Exclude<Tok, 'br'>[][] = [[]];
    let used = 0;
    for (const tok of toks) {
      let line = lines[lines.length - 1]!;
      if (tok === 'br') {
        lines.push([]);
        used = 0;
        continue;
      }
      if (tok.t === ' ' && !line.length) continue;
      if (used + tok.w > width && line.length) {
        while (line.length && line[line.length - 1]!.t === ' ') line.pop();
        line = [];
        lines.push(line);
        used = 0;
        if (tok.t === ' ') continue;
      }
      line.push(tok);
      used += tok.w;
    }
    for (const line of lines) {
      this.ensure(lead);
      const lineW = line.reduce((a, t) => a + t.w, 0);
      let x = o.align === 'center' ? x0 + (width - lineW) / 2 : x0;
      for (const t of line) {
        if (t.t !== ' ') this.page.drawText(t.t, { x, y: this.y - size, size, font: t.font, color: o.color ?? INK });
        x += t.w;
      }
      this.y -= lead;
    }
  }
  text(s: string, o: Opts & { bold?: boolean; italic?: boolean } = {}) {
    this.runs([{ text: s, bold: o.bold, italic: o.italic }], o);
  }
  heading(s: string, size = 12) {
    this.ensure(size * 3);
    this.gap(4);
    this.text(s.toUpperCase(), { size, bold: true });
    this.gap(2);
  }
  rule() {
    this.ensure(8);
    this.page.drawLine({ start: { x: M, y: this.y }, end: { x: W - M, y: this.y }, thickness: 0.6, color: GREY });
    this.gap(8);
  }

  /** label/value pairs, two per line (or one when `columns` is 1); empty values are skipped */
  fields(pairs: [string, string | null | undefined][], columns: 1 | 2 = 2, size = 10) {
    const items = pairs.filter(([, v]) => v);
    const colW = this.width / columns;
    for (let i = 0; i < items.length; i += columns) {
      const top = this.y;
      let bottom = top;
      items.slice(i, i + columns).forEach(([label, value], c) => {
        this.y = top;
        const x = M + c * colW;
        this.text(label.toUpperCase(), { size: 7, x, width: colW - 10, color: GREY, bold: true });
        this.text(value!, { size, x, width: colW - 10 });
        bottom = Math.min(bottom, this.y);
      });
      this.y = bottom - 3;
    }
  }

  /** a label on the left and an amount on the right, e.g. a price breakdown */
  amount(label: string, value: string, o: { bold?: boolean; indent?: number; line?: boolean } = {}) {
    const size = 10;
    this.ensure(size * 1.6);
    if (o.line) {
      this.page.drawLine({ start: { x: W - M - 200, y: this.y + 1 }, end: { x: W - M, y: this.y + 1 }, thickness: 0.5, color: GREY });
      this.gap(2);
    }
    const font = this.font(o);
    const top = this.y;
    this.text(label, { size, x: M + (o.indent ?? 0), width: this.width - 130, bold: o.bold });
    const v = this.clean(value);
    this.page.drawText(v, { x: W - M - font.widthOfTextAtSize(v, size), y: top - size, size, font, color: INK });
  }

  /** a box, ticked or not, followed by wrapped text */
  checkbox(checked: boolean, runs: Run[], o: { size?: number; x?: number } = {}) {
    const size = o.size ?? 10;
    const x = o.x ?? M;
    const box = size + 1;
    this.ensure(box + 4);
    const top = this.y;
    this.page.drawRectangle({ x, y: top - box, width: box, height: box, borderColor: INK, borderWidth: 1 });
    if (checked) {
      this.page.drawLine({ start: { x: x + 2, y: top - box / 2 }, end: { x: x + box / 2 - 1, y: top - box + 2 }, thickness: 1.6, color: INK });
      this.page.drawLine({ start: { x: x + box / 2 - 1, y: top - box + 2 }, end: { x: x + box - 2, y: top - 2 }, thickness: 1.6, color: INK });
    }
    this.runs(runs, { size, x: x + box + 8 });
    this.gap(3);
  }

  /** boxes side by side, each a bold title, a small note and a value at the bottom (the Truth in Lending box) */
  boxes(items: { title: string; note: string; value: string; strong?: boolean }[], height = 92) {
    this.ensure(height + 6);
    const top = this.y;
    const w = this.width / items.length;
    items.forEach((it, i) => {
      const x = M + i * w;
      this.page.drawRectangle({ x, y: top - height, width: w, height, borderColor: INK, borderWidth: it.strong ? 1.6 : 0.8 });
      this.y = top - 5;
      this.text(it.title.toUpperCase(), { size: 8, bold: true, x: x + 5, width: w - 10 });
      this.text(it.note, { size: 6.5, x: x + 5, width: w - 10, color: GREY });
      const v = this.clean(it.value);
      this.page.drawText(v, { x: x + 5, y: top - height + 8, size: 11, font: this.fonts.b, color: INK });
    });
    this.y = top - height - 8;
  }

  /** a simple table; the header repeats on each new page. `align` 'right' for amounts. */
  table(cols: { label: string; width: number; align?: 'right' }[], rows: string[][], size = 8.5) {
    const lead = size * 1.6;
    const total = cols.reduce((a, c) => a + c.width, 0);
    const xs = cols.map((_, i) => M + (cols.slice(0, i).reduce((a, c) => a + c.width, 0) / total) * this.width);
    const ws = cols.map((c) => (c.width / total) * this.width);
    const draw = (cells: string[], font: PDFFont, color = INK) => {
      cells.forEach((cell, i) => {
        const t = this.clean(cell);
        const tw = font.widthOfTextAtSize(t, size);
        // a right-aligned column keeps a gutter before the next one
        const x = cols[i]!.align === 'right' ? xs[i]! + ws[i]! - tw - 14 : xs[i]! + 2;
        this.page.drawText(t, { x, y: this.y - size, size, font, color });
      });
      this.y -= lead;
    };
    const header = () => {
      draw(cols.map((c) => c.label.toUpperCase()), this.fonts.b, GREY);
      this.page.drawLine({ start: { x: M, y: this.y + lead * 0.15 }, end: { x: W - M, y: this.y + lead * 0.15 }, thickness: 0.5, color: GREY });
    };
    this.ensure(lead * 3);
    header();
    for (const r of rows) {
      if (this.y - lead < M) { this.newPage(); header(); }
      draw(r, this.fonts.r);
    }
  }

  /** signature lines side by side */
  signatures(labels: string[]) {
    this.ensure(50);
    this.gap(28);
    const w = (this.width - 20 * (labels.length - 1)) / labels.length;
    labels.forEach((label, i) => {
      const x = M + i * (w + 20);
      this.page.drawLine({ start: { x, y: this.y }, end: { x: x + w, y: this.y }, thickness: 0.6, color: INK });
      this.page.drawText(this.clean(label), { x, y: this.y - 10, size: 8, font: this.fonts.r, color: GREY });
    });
    this.gap(18);
  }

  /** an image scaled to fit the box, top-left at (x, y) */
  image(img: PDFImage, x: number, maxW: number, maxH: number) {
    const s = Math.min(maxW / img.width, maxH / img.height, 1);
    this.page.drawImage(img, { x, y: this.y - img.height * s, width: img.width * s, height: img.height * s });
    return img.height * s;
  }

  /** the editor's HTML subset (anything else is ignored; the text inside it is kept) */
  html(html: string, size = 9.5) {
    let bold = 0;
    let italic = 0;
    let kind = 'p';
    let prefix = '';
    let block: Run[] = [];
    const lists: { ordered: boolean; n: number }[] = [];
    const flush = () => {
      if (block.some((r) => r.text.trim())) {
        if (kind === 'h2' || kind === 'h3') {
          this.ensure(size * 4);
          this.gap(4);
          this.runs(block.map((r) => ({ ...r, bold: true })), { size: kind === 'h2' ? size + 3 : size + 1.5 });
        } else if (kind === 'li') {
          const indent = 14 * lists.length;
          this.ensure(size * 1.4); // a page break first, so the bullet goes with its text
          this.page.drawText(this.clean(prefix), { x: M + indent - 12, y: this.y - size, size, font: this.fonts.r, color: INK });
          this.runs(block, { size, x: M + indent });
        } else {
          this.runs(block, { size });
        }
        this.gap(kind === 'li' ? 1 : size * 0.6);
      }
      block = [];
      kind = 'p';
    };
    for (const m of html.matchAll(/<(\/?)([a-z0-9]+)[^>]*>|([^<]+)/gi)) {
      const [, close, rawTag, text] = m;
      if (text !== undefined) {
        const t = decode(text).replace(/\s+/g, ' ');
        if (t.trim() || block.length) block.push({ text: t, bold: bold > 0, italic: italic > 0 });
        continue;
      }
      const tag = rawTag!.toLowerCase();
      if (tag === 'strong' || tag === 'b') bold += close ? -1 : 1;
      else if (tag === 'em' || tag === 'i') italic += close ? -1 : 1;
      else if (tag === 'br') block.push({ text: '\n' });
      else if (tag === 'ul' || tag === 'ol') {
        flush();
        if (close) lists.pop();
        else lists.push({ ordered: tag === 'ol', n: 0 });
      } else if (tag === 'li') {
        flush();
        if (!close) {
          const l = lists[lists.length - 1];
          kind = 'li';
          prefix = !l || !l.ordered ? '•' : `${++l.n}.`;
        }
      } else if (tag === 'p' || tag === 'h2' || tag === 'h3' || tag === 'div') {
        flush();
        if (!close) kind = tag === 'div' ? 'p' : tag;
      }
      bold = Math.max(0, bold);
      italic = Math.max(0, italic);
    }
    flush();
  }

  /** page numbers at the bottom of every page */
  async save() {
    const pages = this.doc.getPages().filter((p) => !this.unnumbered.has(p));
    pages.forEach((p, i) => {
      const label = `Page ${i + 1} of ${pages.length}`;
      p.drawText(label, { x: W - M - this.fonts.r.widthOfTextAtSize(label, 7), y: M / 2, size: 7, font: this.fonts.r, color: GREY });
    });
    return Buffer.from(await this.doc.save());
  }
}
