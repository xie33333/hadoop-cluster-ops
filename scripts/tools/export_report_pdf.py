#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
将 report/技术报告.md 导出为排版良好的 PDF：
  1) Markdown → HTML（python-markdown：表格/代码块/目录锚点）
  2) 添加封面、目录（页码由 CSS target-counter 生成）、页眉页脚与分页样式
  3) 调用 WeasyPrint CLI 生成 A4 PDF

依赖：python3-markdown、weasyprint（CLI）、Noto Sans CJK 字体。
用法：python3 scripts/tools/export_report_pdf.py
"""
import html
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import markdown

ROOT = Path(__file__).resolve().parents[2]
REPORT_DIR = ROOT / "report"
MD_FILE = REPORT_DIR / "技术报告.md"
PDF_FILE = REPORT_DIR / "技术报告.pdf"
HTML_FILE = REPORT_DIR / "技术报告.html"

CSS = r"""
@page {
  size: A4;
  margin: 19mm 15mm 17mm 15mm;
  @top-left {
    content: "Hadoop 集群搭建与运维实践 · 技术报告";
    font-family: "Noto Sans CJK SC", sans-serif;
    font-size: 7.6pt;
    color: #6b7785;
    vertical-align: bottom;
    padding-bottom: 3mm;
  }
  @top-right {
    content: "2026-12-20";
    font-family: "Noto Sans CJK SC", sans-serif;
    font-size: 7.6pt;
    color: #6b7785;
    vertical-align: bottom;
    padding-bottom: 3mm;
  }
  @bottom-center {
    content: "第 " counter(page) " 页 / 共 " counter(pages) " 页";
    font-family: "Noto Sans CJK SC", sans-serif;
    font-size: 7.8pt;
    color: #6b7785;
    vertical-align: top;
    padding-top: 2.5mm;
  }
}
@page cover {
  margin: 0;
  @top-left { content: none; }
  @top-right { content: none; }
  @bottom-center { content: none; }
}
* { box-sizing: border-box; }
html, body { margin: 0; padding: 0; }
body {
  font-family: "Noto Sans CJK SC", "WenQuanYi Zen Hei", sans-serif;
  font-size: 9.7pt;
  line-height: 1.66;
  color: #20252b;
  text-align: justify;
  word-wrap: break-word;
}
/* ---------- 封面 ---------- */
.cover {
  page: cover;
  position: relative;
  width: 210mm;
  height: 297mm;
  background: #ffffff;
  overflow: hidden;
  break-after: page;
}
.cover .band-top {
  position: absolute; top: 0; left: 0; width: 210mm; height: 58mm;
  background: linear-gradient(135deg, #123c69 0%, #1f5f99 58%, #2f80c9 100%);
}
.cover .band-top::after {
  content: ""; position: absolute; right: -18mm; bottom: -34mm;
  width: 92mm; height: 92mm; border-radius: 50%;
  background: rgba(255,255,255,0.08);
}
.cover .band-bottom {
  position: absolute; left: 0; bottom: 0; width: 210mm; height: 16mm;
  background: #123c69;
}
.cover .course {
  position: absolute; top: 24mm; left: 22mm; right: 22mm;
  color: #dcecff; font-size: 11.5pt; letter-spacing: 0.6pt; font-weight: 500;
}
.cover .course-sub {
  position: absolute; top: 35mm; left: 22mm; right: 22mm;
  color: rgba(255,255,255,0.78); font-size: 9pt;
}
.cover .cover-title {
  position: absolute; top: 86mm; left: 22mm; right: 22mm;
  margin: 0; padding: 0; border: none; break-before: auto;
  font-size: 27pt; line-height: 1.35; color: #102a43; font-weight: 700;
  letter-spacing: 0.3pt;
}
.cover .cover-rule {
  position: absolute; top: 126mm; left: 22mm; width: 34mm; height: 2.4mm;
  background: #2f80c9;
}
.cover .cover-sub {
  position: absolute; top: 135mm; left: 22mm; right: 30mm;
  font-size: 13pt; line-height: 1.7; color: #334e68;
}
.cover .cover-meta {
  position: absolute; top: 186mm; left: 22mm; width: 112mm;
  border-top: 0.6pt solid #cbd5e1; padding-top: 6mm;
  font-size: 11pt; line-height: 2.05; color: #243b53;
}
.cover .cover-meta p { margin: 0; }
.cover .cover-meta .label { display: inline-block; width: 24mm; color: #627d98; }
.cover .cover-note {
  position: absolute; bottom: 30mm; left: 22mm; right: 22mm;
  font-size: 8.6pt; color: #7b8794;
}
.cover .cover-date {
  position: absolute; bottom: 30mm; right: 22mm;
  font-size: 10pt; color: #334e68;
}
/* ---------- 目录 ---------- */
.toc-page { break-after: page; }
.toc-page h1 {
  break-before: auto; border: none; padding: 0 0 4mm 0; margin: 0 0 6mm 0;
  font-size: 20pt; color: #102a43; border-bottom: 1.4pt solid #1f5f99;
}
.toc-list { list-style: none; margin: 0; padding: 0; }
.toc-list li { margin: 0; padding: 0; }
.toc-list a {
  color: #20252b; text-decoration: none;
  display: block; border-bottom: 0.45pt dotted #cbd5e1;
  padding: 1.45mm 0;
}
.toc-list a::after {
  content: target-counter(attr(href), page);
  float: right; color: #486581; font-size: 9pt;
}
.toc-l1 > li > a { font-weight: 700; color: #102a43; font-size: 10.4pt; margin-top: 1.6mm; }
.toc-l2 > li > a { padding-left: 7mm; font-size: 9.2pt; color: #334e68; padding-top: 1.0mm; padding-bottom: 1.0mm; }
/* ---------- 正文标题 ---------- */
#content > h1 {
  break-before: page;
  font-size: 18.5pt; line-height: 1.35; color: #102a43;
  margin: 0 0 5mm 0; padding: 0 0 3mm 0;
  border-bottom: 1.5pt solid #1f5f99;
}
#content > h1:first-child { break-before: avoid; }
h2 {
  font-size: 13.2pt; color: #123c69; margin: 6.5mm 0 2.6mm 0;
  padding-left: 2.8mm; border-left: 1.4mm solid #2f80c9;
  line-height: 1.4; break-after: avoid;
}
h3 {
  font-size: 11pt; color: #1f4e79; margin: 4.6mm 0 2mm 0;
  line-height: 1.45; break-after: avoid;
}
h4 { font-size: 10pt; color: #243b53; margin: 3.6mm 0 1.6mm 0; break-after: avoid; }
p { margin: 0 0 2.5mm 0; orphans: 2; widows: 2; }
strong { color: #102a43; }
a { color: #1f5f99; text-decoration: none; word-break: break-all; }
hr { display: none; }
/* ---------- 列表 ---------- */
ul, ol { margin: 0 0 2.8mm 0; padding-left: 6.2mm; }
li { margin: 0 0 1.1mm 0; }
li > p { margin-bottom: 1.2mm; }
/* ---------- 引用 ---------- */
blockquote {
  margin: 2.5mm 0 3.2mm 0; padding: 2.6mm 4mm;
  background: #f0f6fc; border-left: 1.2mm solid #2f80c9;
  color: #243b53; font-size: 9.1pt; break-inside: avoid;
}
blockquote p:last-child { margin-bottom: 0; }
/* ---------- 代码 ---------- */
code {
  font-family: "DejaVu Sans Mono", "Noto Sans CJK SC", monospace;
  font-size: 8.3pt; background: #eef2f7; color: #102a43;
  padding: 0 1.2mm; border-radius: 0.8mm;
  word-break: break-all;
}
pre {
  margin: 2.4mm 0 3.4mm 0; padding: 2.8mm 3.4mm;
  background: #f6f8fb; border: 0.5pt solid #d9e2ec;
  border-left: 1.2mm solid #486581; border-radius: 1.2mm;
  font-size: 7.7pt; line-height: 1.48; color: #1f2933;
  white-space: pre-wrap; word-break: break-all;
  break-inside: avoid;
}
pre code {
  background: transparent; padding: 0; font-size: 7.7pt;
  color: #1f2933; border-radius: 0;
  white-space: pre-wrap; word-break: break-all;
}
/* ---------- 表格 ---------- */
table {
  width: 100%; border-collapse: collapse; margin: 2.6mm 0 4mm 0;
  font-size: 8.3pt; line-height: 1.48;
}
thead { display: table-header-group; }
tr { break-inside: avoid; }
th, td {
  border: 0.5pt solid #c7d2de; padding: 1.5mm 1.8mm;
  vertical-align: top; text-align: left;
  word-break: break-word; overflow-wrap: anywhere;
}
th { background: #e9f1fa; color: #102a43; font-weight: 700; }
tbody tr:nth-child(even) { background: #f8fafc; }
td code, th code { font-size: 7.6pt; padding: 0; background: transparent; }

/* ---------- 摘要总表列宽 ---------- */
table.summary-table { table-layout: fixed; font-size: 8.0pt; }
table.summary-table th:nth-child(1), table.summary-table td:nth-child(1) { width: 26%; }
table.summary-table th:nth-child(2), table.summary-table td:nth-child(2) { width: 7%; white-space: nowrap; text-align: center; }
table.summary-table th:nth-child(3), table.summary-table td:nth-child(3) { width: 53%; }
table.summary-table th:nth-child(4), table.summary-table td:nth-child(4) { width: 14%; white-space: nowrap; text-align: center; }


/* ---------- 附录截图索引表 ---------- */
table.appendix-table { table-layout: fixed; font-size: 7.9pt; }
table.appendix-table th:nth-child(1), table.appendix-table td:nth-child(1) { width: 6%; white-space: nowrap; text-align: center; }
table.appendix-table th:nth-child(2), table.appendix-table td:nth-child(2) { width: 58%; }
table.appendix-table th:nth-child(3), table.appendix-table td:nth-child(3) { width: 10%; white-space: nowrap; }
table.appendix-table th:nth-child(4), table.appendix-table td:nth-child(4) { width: 26%; }

/* ---------- 图片与图注 ---------- */
figure {
  margin: 3.2mm 0 4.2mm 0; text-align: center;
  break-inside: avoid; page-break-inside: avoid;
}
figure img {
  display: block; margin: 0 auto;
  max-width: 100%; max-height: 196mm; width: auto; height: auto;
  border: 0.5pt solid #cbd5e1; border-radius: 1.2mm;
}
figcaption {
  margin-top: 1.8mm; font-size: 8.5pt; color: #52606d;
  line-height: 1.45; text-align: center;
}
p > img { max-width: 100%; max-height: 196mm; display: block; margin: 2mm auto; }
"""


def strip_first_title(md_text: str) -> str:
    """去掉 Markdown 开头的标题与元信息块（封面已包含），正文从「摘要与完成情况」开始。"""
    m = re.search(r"\n---\s*\n", md_text)
    if m:
        body = md_text[m.end():]
    else:
        body = md_text
    # 将正文标题层级整体上提一级：## -> #，### -> ##，#### -> ###
    lines = []
    in_fence = False
    for line in body.splitlines():
        if line.strip().startswith("```"):
            in_fence = not in_fence
            lines.append(line)
            continue
        if not in_fence:
            if line.startswith("#### "):
                line = "### " + line[5:]
            elif line.startswith("### "):
                line = "## " + line[4:]
            elif line.startswith("## "):
                line = "# " + line[3:]
        lines.append(line)
    return "\n".join(lines)


def build_html(md_text: str) -> str:
    md = markdown.Markdown(extensions=["extra", "toc", "sane_lists"], extension_configs={
        "toc": {"permalink": False, "slugify": lambda value, sep: "sec-" + str(abs(hash(value)) % 1000000)}
    })
    body = md.convert(md_text)
    # 首个表格为摘要总表，单独设置列宽
    body = body.replace("<table>", '<table class="summary-table">', 1)
    # 最后一个表格为附录截图索引，单独设置列宽
    idx = body.rfind("<table>")
    if idx != -1:
        body = body[:idx] + '<table class="appendix-table">' + body[idx + len("<table>"):]

    # 将「图片段落 + 斜体图注段落」合并为 <figure><img><figcaption>
    body = re.sub(
        r'<p>\s*(<img [^>]*>)\s*</p>\s*<p>\s*<em>(.*?)</em>\s*</p>',
        r'<figure>\1<figcaption>\2</figcaption></figure>',
        body, flags=re.S,
    )

    # 生成目录（h1 + h2）
    headings = re.findall(r'<h([12]) id="([^"]+)">(.*?)</h\1>', body, flags=re.S)
    toc1, toc2 = [], []
    for level, hid, inner in headings:
        text = re.sub(r"<[^>]+>", "", inner).strip()
        item = f'<li><a href="#{hid}">{html.escape(text)}</a></li>'
        (toc1 if level == "1" else toc2).append(item)

    toc_html = (
        '<section class="toc-page">'
        '<h1>目 录</h1>'
        f'<ul class="toc-list toc-l1">{"".join(toc1)}</ul>'
        f'<ul class="toc-list toc-l2">{"".join(toc2)}</ul>'
        '</section>'
    )

    cover_html = """
<section class="cover">
  <div class="band-top"></div>
  <div class="course">大数据技术基础 · 期末考试综合项目</div>
  <div class="course-sub">Hadoop 3.3.6 · 三节点集群 · 高可用（HA）· 运维验证</div>
  <h1 class="cover-title">Hadoop 集群搭建与<br/>运维实践</h1>
  <div class="cover-rule"></div>
  <div class="cover-sub">三节点部署、功能与运维验证<br/>及 NameNode 高可用增强技术报告</div>
  <div class="cover-meta">
    <p><span class="label">课程：</span>大数据技术基础</p>
    <p><span class="label">项目：</span>期末考试综合项目（40 分）</p>
    <p><span class="label">姓名：</span>________________</p>
    <p><span class="label">学号：</span>________________</p>
    <p><span class="label">日期：</span>2026 年 12 月 20 日</p>
  </div>
  <div class="cover-note">技术报告 · 含 64 张带编号的过程证据截图 · 配套 Git 仓库与一键复现脚本</div>
  <div class="cover-date">2026-12-20</div>
  <div class="band-bottom"></div>
</section>
"""
    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8"/>
<title>Hadoop 集群搭建与运维实践 技术报告</title>
<style>{CSS}</style>
</head>
<body>
{cover_html}
{toc_html}
<main id="content">
{body}
</main>
</body>
</html>
"""


def main():
    if not MD_FILE.exists():
        sys.exit(f"未找到报告：{MD_FILE}")
    md_text = strip_first_title(MD_FILE.read_text(encoding="utf-8"))
    doc = build_html(md_text)
    HTML_FILE.write_text(doc, encoding="utf-8")
    print(f"[export] HTML 生成：{HTML_FILE.relative_to(ROOT)} ({len(doc):,} chars)")
    cmd = ["weasyprint", "-v", str(HTML_FILE), str(PDF_FILE)]
    print("[export] 调用 WeasyPrint 生成 PDF ...")
    p = subprocess.run(cmd, cwd=str(REPORT_DIR), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    tail = "\n".join([ln for ln in p.stdout.splitlines() if ln.strip()][-8:])
    print(tail)
    if p.returncode != 0 or not PDF_FILE.exists():
        sys.exit(f"WeasyPrint 失败（rc={p.returncode}）")
    if "--keep-html" not in sys.argv:
        HTML_FILE.unlink(missing_ok=True)
    print(f"[export] 完成：{PDF_FILE.relative_to(ROOT)} ({PDF_FILE.stat().st_size / 1024 / 1024:.2f} MB)")


if __name__ == "__main__":
    main()