// ---- HTML → text --------------------------------------------------------------------------------------

const NAMED_ENTITIES: Record<string, string> = {
  nbsp: " ",
  amp: "&",
  lt: "<",
  gt: ">",
  quot: '"',
  apos: "'",
  rarr: "→",
  larr: "←",
  harr: "↔",
  ndash: "–",
  mdash: "—",
  middot: "·",
  bull: "•",
  hellip: "…",
  copy: "©",
  reg: "®",
  trade: "™",
  rsquo: "'",
  lsquo: "'",
  rdquo: '"',
  ldquo: '"',
  times: "×",
  ensp: " ",
  emsp: " ",
  thinsp: " ",
  zwnj: "",
  zwj: "",
  shy: "",
  deg: "°",
  raquo: "»",
  laquo: "«",
  rupee: "₹",
  inr: "₹",
};

export function decodeEntities(text: string): string {
  return text.replace(/&(#x[0-9a-f]{1,6}|#\d{1,7}|[a-z][a-z0-9]{1,31});/gi, (whole, ent: string) => {
    if (ent[0] === "#") {
      const code = ent[1] === "x" || ent[1] === "X" ? parseInt(ent.slice(2), 16) : parseInt(ent.slice(1), 10);
      if (!Number.isFinite(code) || code <= 0 || code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff)) return "";
      return String.fromCodePoint(code);
    }
    const named = NAMED_ENTITIES[ent.toLowerCase()];
    return named ?? whole;
  });
}

/** Invisible characters marketing emails use as preheader padding. */
const INVISIBLE = /[­͏​-‏⁠﻿]/g;

/** Tidies plain text: no quote markers, no invisible padding, single spaces, at most one blank line. */
export function normaliseText(text: string): string {
  return text
    .replace(/\r\n?/g, "\n")
    .replace(INVISIBLE, "")
    .replace(/ /g, " ")
    .split("\n")
    .map((line) => line.replace(/^(?:\s*>)+\s?/, "").replace(/[ \t\f\v]+/g, " ").trim())
    .join("\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

/**
 * Readable text from an HTML email: scripts, styles and comments go, block elements become line
 * breaks, table cells are separated by " | " so a row such as "6E 2341 | DEL | BOM" stays on one line.
 */
export function htmlToText(html: string): string {
  let t = html
    .replace(/<!--[\s\S]*?-->/g, " ")
    .replace(/<(script|style|head|title|noscript|template|svg)\b[^>]*>[\s\S]*?<\/\1\s*>/gi, " ")
    // source whitespace is not significant in HTML; only tags make line breaks
    .replace(/\s+/g, " ")
    // a <br> inside an innermost table cell stays on the row ("Delhi (DEL) · Terminal 1")
    .replace(
      /(<t[dh]\b[^>]*>)((?:(?!<\/?(?:t[dh]|table)\b)[\s\S])*?)(<\/t[dh]\s*>)/gi,
      (_m, open: string, inner: string, close: string) => open + inner.replace(/<br\s*\/?>/gi, " · ") + close,
    )
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<\/(t[dh])\s*>/gi, "\t")
    .replace(/<li\b[^>]*>/gi, "\n- ")
    .replace(
      /<\/?(p|div|tr|table|tbody|thead|tfoot|h[1-6]|ul|ol|li|section|article|header|footer|blockquote|center|hr)\b[^>]*>/gi,
      "\n",
    )
    .replace(/<[^>]*>/g, "");
  t = decodeEntities(t).replace(INVISIBLE, "").replace(/ /g, " ");
  const lines = t.replace(/\r\n?/g, "\n").split("\n").map((line) =>
    line.split("\t").map((cell) => cell.replace(/[ \f\v]+/g, " ").trim()).filter((cell) => cell !== "").join(" | ")
  );
  return lines.join("\n").replace(/\n{3,}/g, "\n\n").trim();
}

/** Flight-number-like tokens ("6E 2341", "AI-101", "QP1123"), used to choose and focus text. */
const FLIGHT_LIKE = /\b(?:[A-Z][A-Z0-9]|[0-9][A-Z])[ -]?\d{2,4}\b/g;

function flightLikeCount(text: string): number {
  return text.match(FLIGHT_LIKE)?.length ?? 0;
}

/** The better of the plain-text and HTML parts: more flight numbers wins, then the longer one. */
export function pickEmailText(text: string, html: string): string {
  const plain = normaliseText(text);
  const fromHtml = html ? htmlToText(html) : "";
  if (!fromHtml) return plain;
  if (!plain) return fromHtml;
  const a = flightLikeCount(plain), b = flightLikeCount(fromHtml);
  if (a !== b) return a > b ? plain : fromHtml;
  return plain.length >= fromHtml.length ? plain : fromHtml;
}

/**
 * Text no longer than [max]: when it is longer, the parts around flight numbers and PNRs are kept
 * (1200 characters either side), in order, joined by "…" lines.
 */
export function focusText(text: string, max: number): string {
  if (text.length <= max) return text;
  const pad = 1200;
  const spans: [number, number][] = [];
  const anchors = new RegExp(`${FLIGHT_LIKE.source}|\\b(?:PNR|[Bb]ooking [Rr]ef)`, "g");
  for (const m of text.matchAll(anchors)) {
    const start = Math.max(0, m.index! - pad), end = Math.min(text.length, m.index! + m[0].length + pad);
    const last = spans[spans.length - 1];
    if (last && start <= last[1]) last[1] = Math.max(last[1], end);
    else spans.push([start, end]);
  }
  if (!spans.length) return text.slice(0, max);
  let out = "";
  for (const [a, b] of spans) {
    const piece = (out ? "\n…\n" : "") + text.slice(a, b);
    if (out.length + piece.length > max) {
      out += piece.slice(0, max - out.length);
      break;
    }
    out += piece;
  }
  return out;
}

// ---- PDF text (best effort, no dependencies) ----------------------------------------------------------

function latin1(bytes: Uint8Array): string {
  let out = "";
  for (let i = 0; i < bytes.length; i += 0x8000) out += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return out;
}

async function inflate(data: Uint8Array, maxBytes: number): Promise<Uint8Array | null> {
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    const reader = new Blob([data as BlobPart]).stream().pipeThrough(new DecompressionStream("deflate")).getReader();
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.length;
      if (total > maxBytes) {
        await reader.cancel();
        return null;
      }
      chunks.push(value);
    }
  } catch {
    // corrupt data, or junk after the end of the deflate stream: keep what was inflated, if anything
    if (!chunks.length) return null;
  }
  const out = new Uint8Array(total);
  let o = 0;
  for (const c of chunks) {
    out.set(c, o);
    o += c.length;
  }
  return out;
}

/** Reads a PDF literal string starting after "(" at [i]; returns the text and the index after ")". */
function readLiteral(src: string, i: number): [string, number] {
  let depth = 1, out = "";
  while (i < src.length) {
    const c = src[i++];
    if (c === "\\") {
      const n = src[i++];
      if (n === undefined) break;
      if (n === "n") out += "\n";
      else if (n === "r") out += "\r";
      else if (n === "t") out += "\t";
      else if (n === "b" || n === "f") out += "";
      else if (n === "\r" || n === "\n") {
        if (n === "\r" && src[i] === "\n") i++; // line continuation
      } else if (/[0-7]/.test(n)) {
        let oct = n;
        while (oct.length < 3 && /[0-7]/.test(src[i] ?? "")) oct += src[i++];
        out += String.fromCharCode(parseInt(oct, 8) & 0xff);
      } else out += n; // \( \) \\ and unknown escapes
    } else if (c === "(") {
      depth++;
      out += c;
    } else if (c === ")") {
      if (--depth === 0) break;
      out += c;
    } else out += c;
  }
  return [out, i];
}

function readHex(src: string, i: number): [string, number] {
  const end = src.indexOf(">", i);
  const hex = src.slice(i, end < 0 ? src.length : end).replace(/[^0-9a-fA-F]/g, "");
  let out = "";
  for (let k = 0; k + 1 < hex.length; k += 2) out += String.fromCharCode(parseInt(hex.slice(k, k + 2), 16));
  return [out, end < 0 ? src.length : end + 1];
}

/** Text drawn by one content stream: Tj, TJ, ' and " operators; line moves become newlines. */
export function contentStreamText(src: string): string {
  let out = "";
  let pending: string[] = []; // strings since the last operator
  let i = 0;
  while (i < src.length) {
    const c = src[i];
    if (c === "(") {
      const [t, next] = readLiteral(src, i + 1);
      pending.push(t);
      i = next;
    } else if (c === "<" && src[i + 1] !== "<") {
      const [t, next] = readHex(src, i + 1);
      pending.push(t);
      i = next;
    } else if (c === "[") {
      pending = [];
      i++;
    } else if (c === "]") {
      i++;
    } else if (c === "%") {
      while (i < src.length && src[i] !== "\n" && src[i] !== "\r") i++;
    } else if (/[A-Za-z'"*]/.test(c)) {
      let op = "";
      while (i < src.length && /[A-Za-z'"*]/.test(src[i])) op += src[i++];
      if (op === "Tj" || op === "TJ") out += pending.join("");
      else if (op === "'" || op === '"') out += "\n" + pending.join("");
      else if (op === "Td" || op === "TD" || op === "T*" || op === "Tm" || op === "ET") out += "\n";
      pending = [];
    } else if ((c === "-" || c === "." || /\d/.test(c)) && pending.length) {
      // a TJ kerning number: a big negative gap is a word space
      const m = /^-?\d*\.?\d+/.exec(src.slice(i, i + 16));
      if (m && Number(m[0]) < -200) pending.push(" ");
      i += m ? m[0].length : 1;
    } else {
      i++;
    }
  }
  return out;
}

/** Plain-looking text: mostly letters, digits, spaces and punctuation, with some real words. */
export function looksLikeText(text: string): boolean {
  const compact = text.replace(/\s+/g, " ").trim();
  if (compact.length < 20) return false;
  const good = compact.match(/[A-Za-z0-9 .,:;\/()\-+'"@&#₹→|]/g)?.length ?? 0;
  return good / compact.length >= 0.85 && /[A-Za-z]{3,}/.test(compact);
}

/**
 * Best-effort text of a PDF: uncompressed and FlateDecode content streams, standard-encoded fonts only.
 * Returns null when no readable text comes out (scanned tickets, CID fonts, encrypted files); such
 * attachments are skipped rather than sent to the model as garbage.
 */
export async function pdfText(bytes: Uint8Array): Promise<string | null> {
  if (latin1(bytes.subarray(0, 1024)).indexOf("%PDF-") < 0) return null;
  const src = latin1(bytes);
  if (/\/Encrypt\b/.test(src)) return null;
  const parts: string[] = [];
  let total = 0;
  const re = /stream\r?\n/g;
  let m: RegExpExecArray | null;
  let streams = 0;
  while ((m = re.exec(src)) && streams < 300 && total < 60_000) {
    streams++;
    const start = m.index + m[0].length;
    const end = src.indexOf("endstream", start);
    if (end < 0) break;
    const dict = src.slice(Math.max(0, src.lastIndexOf("obj", m.index)), m.index);
    re.lastIndex = end + 9;
    if (/\/(Subtype\s*\/Image|Type\s*\/XRef|Type\s*\/ObjStm|Type\s*\/Metadata)/.test(dict)) continue;
    if (/\/Length1|\/Length2|\/Length3|\/Subtype\s*\/(Type1C|CIDFontType0C|OpenType)/.test(dict)) continue; // fonts
    // /Length when it is a direct number, else up to "endstream" minus the end-of-line before it
    const declared = /\/Length\s+(\d+)(?!\s+\d+\s+R)/.exec(dict);
    const len = declared ? Number(declared[1]) : -1;
    let stop = end;
    if (len >= 0 && start + len <= end) stop = start + len;
    else if (src[stop - 1] === "\n") stop -= src[stop - 2] === "\r" ? 2 : 1;
    else if (src[stop - 1] === "\r") stop -= 1;
    let data = bytes.subarray(start, stop);
    const filters = /\/Filter\s*(\[[^\]]*\]|\/\w+)/.exec(dict)?.[1] ?? "";
    if (filters) {
      if (filters.replace(/[\[\]\s]/g, "") !== "/FlateDecode") continue; // DCT, LZW, ASCII85 …: skip
      const inflated = await inflate(data, 2 * 1024 * 1024);
      if (!inflated) continue;
      data = inflated;
    }
    const content = latin1(data);
    if (!/\bT[jJ]\b|'/.test(content)) continue;
    const text = contentStreamText(content);
    if (text.trim()) {
      parts.push(text);
      total += text.length;
    }
  }
  const out = normaliseText(parts.join("\n"));
  return looksLikeText(out) ? out : null;
}
