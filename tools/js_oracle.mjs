#!/usr/bin/env node
// 官方 CodeAudio JS 解码器 oracle。
//
// 用法：
//   node tools/js_oracle.mjs <decoder.svg> <target.svg> <out.f32> [out.json]
//
// <decoder.svg> 必须是官方示例（内嵌 <script> 解码器），例如 fixtures/official/tea.svg。
// 脚本只替换官方 IIFE 末尾的 window.addEventListener("load", ...) 接线，
// 解码函数本身逐字节保留；DOMParser 用最小 DOM shim 提供。

import { readFileSync, writeFileSync } from "node:fs";
import { createHash } from "node:crypto";

class Element {
  constructor(localName, namespaceURI, attrs, line, column) {
    this.localName = localName;
    this.namespaceURI = namespaceURI;
    this.attrs = attrs;
    this.children = [];
    this.line = line;
    this.column = column;
  }
  get id() {
    return this.attrs.get("id") ?? "";
  }
  getAttribute(name) {
    return this.attrs.has(name) ? this.attrs.get(name) : null;
  }
  hasAttribute(name) {
    return this.attrs.has(name);
  }
  getElementsByTagNameNS(ns, name) {
    const out = [];
    const walk = (node) => {
      if (node.namespaceURI === ns && node.localName === name) out.push(node);
      for (const child of node.children) walk(child);
    };
    walk(this);
    return out;
  }
}

function decodeEntities(text) {
  return text
    .replaceAll("&lt;", "<")
    .replaceAll("&gt;", ">")
    .replaceAll("&quot;", '"')
    .replaceAll("&apos;", "'")
    .replaceAll("&amp;", "&");
}

function parseXml(source) {
  let pos = 0;
  let line = 1;
  let column = 1;
  const length = source.length;
  const advance = (n) => {
    for (let i = 0; i < n && pos < length; i++) {
      if (source[pos] === "\n") {
        line++;
        column = 1;
      } else {
        column++;
      }
      pos++;
    }
  };
  const skipSpace = () => {
    while (pos < length && /\s/.test(source[pos])) advance(1);
  };
  const starts = (text) => source.startsWith(text, pos);
  const readName = () => {
    const start = pos;
    while (pos < length && !/[\s/>=]/.test(source[pos])) advance(1);
    if (pos === start) throw new Error(`expected name at ${line}:${column}`);
    return source.slice(start, pos);
  };
  const skipMisc = () => {
    for (;;) {
      skipSpace();
      if (starts("<!--")) {
        const end = source.indexOf("-->", pos + 4);
        if (end < 0) throw new Error(`unterminated comment at ${line}:${column}`);
        advance(end + 3 - pos);
      } else if (starts("<?")) {
        const end = source.indexOf("?>", pos + 2);
        if (end < 0) throw new Error(`unterminated PI at ${line}:${column}`);
        advance(end + 2 - pos);
      } else {
        break;
      }
    }
  };
  const parseElement = (parentNs) => {
    const elLine = line;
    const elColumn = column;
    if (source[pos] !== "<") throw new Error(`expected < at ${line}:${column}`);
    advance(1);
    const name = readName();
    const attrs = new Map();
    for (;;) {
      skipSpace();
      if (starts("/>") || source[pos] === ">") break;
      const attrName = readName();
      skipSpace();
      if (source[pos] !== "=") throw new Error(`expected = at ${line}:${column}`);
      advance(1);
      skipSpace();
      const quote = source[pos];
      if (quote !== '"' && quote !== "'") throw new Error(`expected quote at ${line}:${column}`);
      advance(1);
      const start = pos;
      while (pos < length && source[pos] !== quote) advance(1);
      if (pos >= length) throw new Error(`unterminated attribute at ${line}:${column}`);
      attrs.set(attrName, decodeEntities(source.slice(start, pos)));
      advance(1);
    }
    let ns = parentNs;
    if (attrs.has("xmlns")) ns = attrs.get("xmlns");
    const element = new Element(name, ns, attrs, elLine, elColumn);
    if (starts("/>")) {
      advance(2);
      return element;
    }
    advance(1);
    for (;;) {
      if (pos >= length) throw new Error(`unexpected EOF at ${line}:${column}`);
      if (starts("</")) {
        advance(2);
        const closeName = readName();
        skipSpace();
        if (source[pos] !== ">") throw new Error(`expected > at ${line}:${column}`);
        advance(1);
        if (closeName !== name) throw new Error(`mismatched </${closeName}> at ${line}:${column}`);
        return element;
      }
      if (starts("<!--")) {
        const end = source.indexOf("-->", pos + 4);
        if (end < 0) throw new Error(`unterminated comment at ${line}:${column}`);
        advance(end + 3 - pos);
        continue;
      }
      if (starts("<?") ) {
        const end = source.indexOf("?>", pos + 2);
        if (end < 0) throw new Error(`unterminated PI at ${line}:${column}`);
        advance(end + 2 - pos);
        continue;
      }
      if (starts("<![CDATA[")) {
        const end = source.indexOf("]]>", pos + 9);
        if (end < 0) throw new Error(`unterminated CDATA at ${line}:${column}`);
        advance(end + 3 - pos);
        continue;
      }
      if (starts("<!")) throw new Error(`forbidden declaration at ${line}:${column}`);
      if (source[pos] === "<") {
        element.children.push(parseElement(ns));
        continue;
      }
      const start = pos;
      while (pos < length && source[pos] !== "<") advance(1);
      void start;
    }
  };
  skipMisc();
  const root = parseElement("");
  return root;
}

class Document {
  constructor(root) {
    this.documentElement = root;
  }
  querySelector() {
    return null;
  }
}

class DOMParser {
  parseFromString(source) {
    return new Document(parseXml(source));
  }
}

const [decoderPath, targetPath, outPath, jsonPath] = process.argv.slice(2);
if (!decoderPath || !targetPath || !outPath) {
  console.error("usage: node tools/js_oracle.mjs <decoder.svg> <target.svg> <out.f32> [out.json]");
  process.exit(2);
}

const decoderSvg = readFileSync(decoderPath, "utf8");
const match = /<script>([\s\S]*?)<\/script>/.exec(decoderSvg);
if (!match) {
  console.error(`no embedded <script> found in ${decoderPath}`);
  process.exit(3);
}
let body = match[1].replace(/^\s*<!\[CDATA\[/, "").replace(/\]\]>\s*$/, "");
const cut = body.indexOf('window.addEventListener("load"');
if (cut < 0) {
  console.error("official decoder wiring point not found");
  process.exit(3);
}
body = `return ${body.slice(0, cut).trimStart()}\nreturn { synthesizeAudio, readAudioParameters };\n})();`;
const factory = new Function("DOMParser", "document", body);
const debugRoot = parseXml(decoderSvg);
if (process.env.DEBUG_DOM) {
  console.error("root", debugRoot.localName, debugRoot.namespaceURI, "children", debugRoot.children.length);
  console.error("audio", debugRoot.getElementsByTagNameNS("urn:audio-mdct", "audio").length);
  console.error("svgs", debugRoot.getElementsByTagNameNS("http://www.w3.org/2000/svg", "svg").length);
  const names = (n, d) => { console.error(" ".repeat(d) + n.localName + "@" + n.line); for (const c of n.children) names(c, d + 1); };
  names(debugRoot, 0);
}
const document = new Document(debugRoot);
const api = factory(DOMParser, document);
if (typeof api.synthesizeAudio !== "function") {
  console.error("synthesizeAudio was not exported");
  process.exit(3);
}

let target = readFileSync(targetPath, "utf8");
if (!/<audio[\s>]/.test(target.replace(/<!\[CDATA\[[\s\S]*?\]\]>/g, ""))) {
  const cdata = /<!\[CDATA\[([\s\S]*?)\]\]>/g;
  let matchCdata;
  while ((matchCdata = cdata.exec(target))) {
    if (/<audio[\s>]/.test(matchCdata[1])) {
      target = matchCdata[1];
      break;
    }
  }
}
const decoded = api.synthesizeAudio(target);
const samples = decoded.samples;
const buffer = Buffer.alloc(samples.length * 4);
for (let i = 0; i < samples.length; i++) buffer.writeFloatLE(samples[i], i * 4);
writeFileSync(outPath, buffer);

let peak = 0;
let sumSquares = 0;
for (const sample of samples) {
  peak = Math.max(peak, Math.abs(sample));
  sumSquares += sample * sample;
}
const info = {
  file: targetPath,
  rate: decoded.rate,
  length: samples.length,
  duration: decoded.duration,
  peak,
  rms: Math.sqrt(sumSquares / samples.length),
  sha256: createHash("sha256").update(buffer).digest("hex"),
  first: Array.from(samples.slice(0, 8)),
  last: Array.from(samples.slice(-8)),
};
if (jsonPath) writeFileSync(jsonPath, `${JSON.stringify(info, null, 2)}\n`);
console.log(JSON.stringify(info));
