// A small in-memory stand-in for the parts of the Office Scripts API the two scripts use,
// so they can be type-checked (tsc --strict) and run in Node. Not part of the deliverable.
namespace ExcelScript {
  export enum SheetVisibility { visible = "Visible", hidden = "Hidden", veryHidden = "VeryHidden" }
  export enum ConditionalFormatType { custom = "Custom" }
  export enum VerticalAlignment { top = "Top" }
  export enum HorizontalAlignment { left = "Left" }
  type Cell = string | number | boolean;

  function colIndex(letters: string): number {
    let n = 0;
    for (const ch of letters) { n = n * 26 + (ch.charCodeAt(0) - 64); }
    return n - 1;
  }
  function colName(i: number): string {
    let s = ""; i += 1;
    while (i > 0) { const m = (i - 1) % 26; s = String.fromCharCode(65 + m) + s; i = Math.floor((i - 1) / 26); }
    return s;
  }

  export class Font { setBold(b: boolean) { } setSize(n: number) { } }
  export class Fill { color = ""; setColor(c: string) { this.color = c; } }
  export class RangeFormat {
    constructor(private ws: Worksheet, private c0: number) { }
    setColumnWidth(w: number) { this.ws.widths[this.c0] = w; }
    setVerticalAlignment(a: VerticalAlignment) { }
    setHorizontalAlignment(a: HorizontalAlignment) { }
    setWrapText(b: boolean) { }
    getFont() { return new Font(); }
    getFill() { return new Fill(); }
  }
  export class ConditionalRule { formula = ""; setFormula(f: string) { this.formula = f; } }
  export class CustomConditionalFormat {
    rule = new ConditionalRule(); fill = new Fill();
    getRule() { return this.rule; }
    getFormat() { const f = this.fill; return { getFill: () => f }; }
  }
  export class ConditionalFormat {
    custom = new CustomConditionalFormat();
    getCustom(): CustomConditionalFormat | undefined { return this.custom; }
  }
  export class Range {
    constructor(public ws: Worksheet, public r0: number, public c0: number, public rows: number, public cols: number) { }
    setValues(v: Cell[][]) {
      if (v.length !== this.rows || v.some((r) => r.length !== this.cols)) {
        throw new Error(`setValues: ${v.length}x${v[0] ? v[0].length : 0} into ${this.rows}x${this.cols}`);
      }
      v.forEach((row, i) => row.forEach((x, j) => this.ws.cells.set(`${this.r0 + i},${this.c0 + j}`, x)));
    }
    setValue(x: Cell) { this.ws.cells.set(`${this.r0},${this.c0}`, x); }
    getValue(): Cell { const v = this.ws.cells.get(`${this.r0},${this.c0}`); return v === undefined ? "" : v; }
    getValues(): Cell[][] {
      const out: Cell[][] = [];
      for (let i = 0; i < this.rows; i++) {
        const row: Cell[] = [];
        for (let j = 0; j < this.cols; j++) { const v = this.ws.cells.get(`${this.r0 + i},${this.c0 + j}`); row.push(v === undefined ? "" : v); }
        out.push(row);
      }
      return out;
    }
    getAddress() { return `${this.ws.getName()}!${colName(this.c0)}${this.r0 + 1}:${colName(this.c0 + this.cols - 1)}${this.r0 + this.rows}`; }
    getFormat() { return new RangeFormat(this.ws, this.c0); }
    addConditionalFormat(t: ConditionalFormatType) { const cf = new ConditionalFormat(); this.ws.cfs.push(cf); return cf; }
  }
  export class Table {
    name = ""; style = "";
    constructor(public address: string, public headers: boolean) { }
    setName(n: string) { this.name = n; }
    setPredefinedTableStyle(s: string) { this.style = s; }
  }
  export class Worksheet {
    cells: Map<string, Cell> = new Map();
    widths: { [c: number]: number } = {};
    tables: Table[] = [];
    cfs: ConditionalFormat[] = [];
    visibility = SheetVisibility.visible;
    frozenRows = 0;
    constructor(public wb: Workbook, private name: string) { }
    getName() { return this.name; }
    delete() { this.wb.sheets = this.wb.sheets.filter((s) => s !== this); }
    activate() { this.wb.active = this; }
    setVisibility(v: SheetVisibility) { this.visibility = v; }
    getFreezePanes() { const ws = this; return { freezeRows: (n: number) => { ws.frozenRows = n; } }; }
    getRangeByIndexes(r: number, c: number, rows: number, cols: number) { return new Range(this, r, c, rows, cols); }
    getRange(addr: string): Range {
      const m = addr.match(/^([A-Z]+)(\d*)(?::([A-Z]+)(\d*))?$/);
      if (!m) { throw new Error("bad address " + addr); }
      const c0 = colIndex(m[1]);
      const c1 = m[3] ? colIndex(m[3]) : c0;
      const r0 = m[2] ? Number(m[2]) - 1 : 0;
      const r1 = m[4] ? Number(m[4]) - 1 : (m[2] ? r0 : 1048575);
      return new Range(this, r0, c0, r1 - r0 + 1, c1 - c0 + 1);
    }
    getUsedRange(): Range | undefined {
      let rmax = -1, cmax = -1;
      this.cells.forEach((v, k) => { const [r, c] = k.split(",").map(Number); rmax = Math.max(rmax, r); cmax = Math.max(cmax, c); });
      return rmax < 0 ? undefined : new Range(this, 0, 0, rmax + 1, cmax + 1);
    }
    addTable(address: string, headers: boolean) { const t = new Table(address, headers); this.tables.push(t); return t; }
  }
  export class Workbook {
    sheets: Worksheet[] = [];
    active: Worksheet | undefined;
    constructor() { this.sheets.push(new Worksheet(this, "Sheet1")); }
    getWorksheet(n: string): Worksheet | undefined { return this.sheets.find((s) => s.getName() === n); }
    getWorksheets() { return this.sheets.slice(); }
    addWorksheet(n: string) {
      if (this.getWorksheet(n)) { throw new Error("sheet exists: " + n); }
      const s = new Worksheet(this, n); this.sheets.push(s); return s;
    }
  }
}
