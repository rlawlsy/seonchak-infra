// docs/REPORT.md → HTML(+Mermaid) → 브라우저 헤드리스 인쇄로 docs/REPORT.pdf
// 사용: node scripts/build_pdf.js <marked 모듈 경로> <mermaid.min.js 경로> <출력 html 경로>
'use strict';
const fs = require('fs');
const path = require('path');
const { marked } = require(process.argv[2]);
const mermaidPath = process.argv[3];
const outHtml = process.argv[4];
const root = path.resolve(__dirname, '..');
const md = fs.readFileSync(path.join(root, 'docs', 'REPORT.md'), 'utf8');

const renderer = new marked.Renderer();
const origCode = renderer.code.bind(renderer);
renderer.code = (token) => {
  if (token.lang === 'mermaid') return `<pre class="mermaid">${token.text}</pre>`;
  return origCode(token);
};
const body = marked.parse(md, { renderer, gfm: true });
const base = 'file:///' + path.join(root, 'docs').replace(/\\/g, '/') + '/';
const html = `<!doctype html><html lang="ko"><head><meta charset="utf-8"><base href="${base}">
<title>선착 인프라 최종 과제 리포트</title>
<style>
@page { size: A4; margin: 16mm 14mm; }
body { font-family: "Malgun Gothic", "Noto Sans KR", sans-serif; font-size: 10.5pt; line-height: 1.55; color: #1a1a1a; }
h1 { font-size: 20pt; border-bottom: 2px solid #1f3a5f; padding-bottom: 4px; color: #1f3a5f; }
h2 { font-size: 15pt; color: #1f3a5f; border-bottom: 1px solid #c8d3e0; padding-bottom: 2px; margin-top: 22px; page-break-after: avoid; }
h3 { font-size: 12.5pt; color: #24476e; margin-top: 16px; page-break-after: avoid; }
h4 { font-size: 11pt; margin-top: 12px; page-break-after: avoid; }
table { border-collapse: collapse; width: 100%; margin: 8px 0; font-size: 9pt; page-break-inside: avoid; }
th, td { border: 1px solid #c8d3e0; padding: 3px 6px; vertical-align: top; }
th { background: #eef3f8; }
code { font-family: Consolas, monospace; font-size: 8.8pt; background: #f3f5f7; padding: 0 2px; }
pre { background: #f6f8fa; border: 1px solid #e1e4e8; padding: 8px; font-size: 8.5pt; white-space: pre-wrap; word-break: break-all; page-break-inside: avoid; }
pre.mermaid { background: #fff; border: none; text-align: center; }
img { max-width: 100%; page-break-inside: avoid; }
blockquote { border-left: 3px solid #9fb3c8; margin: 8px 0; padding: 2px 10px; color: #444; background: #f8fafc; }
</style></head><body>${body}
<script src="${'file:///' + mermaidPath.replace(/\\/g, '/')}"></script>
<script>mermaid.initialize({ startOnLoad: true, theme: 'neutral', securityLevel: 'loose', flowchart: { useMaxWidth: true } });</script>
</body></html>`;
fs.writeFileSync(outHtml, html, 'utf8');
console.log('html written', outHtml, html.length);
