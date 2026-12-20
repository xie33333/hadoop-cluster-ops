#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
真实命令回显截图器：
  1) 通过 `docker exec <container> bash -lc <cmd>` 在真实容器中执行命令，捕获完整 stdout/stderr/exit code；
  2) 将「提示符 + 命令 + 真实回显」渲染为终端风格 PNG（不伪造任何输出）；
  3) 同时保存原始文本到 evidence/logs/ 与索引 evidence/screenshots/index.json。

用法示例：
  python3 scripts/tools/capture.py shot --fig 1-1 --dir 01-env \
      --name step01-01-master-hostname-hosts --node master \
      --caption "master 主机名、IP 与 /etc/hosts" \
      --cmd "hostname; hostname -I; cat /etc/hosts"
"""
import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
import unicodedata
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[2]
SHOT_ROOT = ROOT / "evidence" / "screenshots"
LOG_ROOT = ROOT / "evidence" / "logs"
INDEX_FILE = SHOT_ROOT / "index.json"

DOCKER_BIN = os.environ.get("DOCKER_BIN", "docker")

# ---- 配色（深色终端） ----
BG = (12, 12, 14)
TITLE_BG = (38, 39, 44)
BODY_BG = (18, 19, 22)
FG = (212, 214, 220)
FG_DIM = (130, 134, 144)
GREEN = (126, 211, 133)
CYAN = (86, 182, 194)
BLUE = (97, 175, 239)
RED = (240, 113, 120)
YELLOW = (229, 192, 123)
WHITE = (245, 246, 250)

FONT_MONO = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
FONT_MONO_BOLD = "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf"
FONT_CJK = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
FONT_CJK_BOLD = "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"

ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07]*\x07|\r")


def strip_ansi(s: str) -> str:
    s = ANSI_RE.sub("", s)
    return s.replace("\r\n", "\n").replace("\r", "")


def char_width(ch: str) -> int:
    """终端列宽：CJK/全角 = 2，其余 = 1。"""
    if ch == "\t":
        return 4
    if unicodedata.combining(ch):
        return 0
    return 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1


def str_width(s: str) -> int:
    return sum(char_width(c) for c in s)


def wrap_line(line: str, max_cols: int) -> list:
    if str_width(line) <= max_cols:
        return [line]
    out, cur, w = [], [], 0
    for ch in line:
        cw = char_width(ch)
        if w + cw > max_cols:
            out.append("".join(cur))
            cur, w = [], 0
        cur.append(ch)
        w += cw
    if cur:
        out.append("".join(cur))
    return out or [""]


class Fonts:
    def __init__(self, size: int):
        self.mono = ImageFont.truetype(FONT_MONO, size)
        self.mono_b = ImageFont.truetype(FONT_MONO_BOLD, size)
        self.cjk = ImageFont.truetype(FONT_CJK, size, index=2)
        self.cjk_b = ImageFont.truetype(FONT_CJK_BOLD, size, index=2)
        self.cell_w = self.mono.getlength("M")
        self.line_h = int(size * 1.46)

    def font_for(self, ch: str, bold: bool):
        if ord(ch) > 0x2E7F:
            return self.cjk_b if bold else self.cjk
        return self.mono_b if bold else self.mono


def draw_text_cells(draw, x, y, text, fonts, fill, bold=False):
    cx = x
    for ch in text:
        cw = char_width(ch)
        font = fonts.font_for(ch, bold)
        if ch == "\t":
            cx += fonts.cell_w * 4
            continue
        draw.text((cx, y), ch, font=font, fill=fill)
        cx += fonts.cell_w * cw


def parse_segments(line: str):
    """把一行拆为 (text, color, bold) 片段：识别提示符、命令与普通输出。"""
    m = re.match(r"^(\[root@([A-Za-z0-9_.-]+) [^\]]+\]# )(.*)$", line)
    if m:
        segs = [(m.group(1), GREEN, True)]
        cmd = m.group(3)
        if cmd.strip():
            segs.append((cmd, WHITE, True))
        return segs, True
    # 输出中的常见高亮
    if re.search(r"(ERROR|Error|Exception|FAILED|Failed|Traceback|refused|not found|No such file)", line):
        return [(line, FG)], False
    return [(line, FG)], False


def render_terminal(text: str, out_path: Path, title: str, subtitle: str,
                    width: int = 1680, font_size: int = 20):
    fonts = Fonts(font_size)
    pad_x, pad_y = 30, 26
    cols = int((width - pad_x * 2) // fonts.cell_w)
    raw_lines = text.replace("\t", "    ").split("\n")
    wrapped = []
    for ln in raw_lines:
        wrapped.extend(wrap_line(ln, cols))

    title_h = 48
    body_h = pad_y * 2 + len(wrapped) * fonts.line_h + 10
    height = title_h + body_h

    img = Image.new("RGB", (width, height), BG)
    draw = ImageDraw.Draw(img)

    # 标题栏
    draw.rectangle([0, 0, width, title_h], fill=TITLE_BG)
    for i, color in enumerate([(255, 95, 86), (255, 189, 46), (39, 201, 63)]):
        cx = 22 + i * 24
        draw.ellipse([cx, 17, cx + 14, 31], fill=color)
    title_font = ImageFont.truetype(FONT_CJK_BOLD, 17, index=2)
    # 标题居中偏左显示
    draw.text((110, 12), title, font=title_font, fill=(220, 223, 228))
    sub_font = ImageFont.truetype(FONT_CJK, 14, index=2)
    sw = sub_font.getlength(subtitle)
    draw.text((width - sw - 24, 16), subtitle, font=sub_font, fill=(150, 155, 165))

    # 正文区域
    draw.rectangle([0, title_h, width, height], fill=BODY_BG)
    # 左侧细线
    draw.rectangle([0, title_h, 1, height], fill=(45, 47, 54))

    y = title_h + pad_y
    for ln in wrapped:
        segs, is_prompt = parse_segments(ln)
        x = pad_x
        if len(segs) == 1:
            color = FG
            # 行级语义着色
            if re.search(r"(ERROR|Exception|FAILED|Traceback|refused|No such file)", ln):
                color = RED
            elif re.search(r"(PASS|HEALTHY|SUCCESS|successfully|Successfully|completed successfully|active$)", ln):
                color = GREEN if "PASS" in ln or "HEALTHY" in ln else FG
            elif ln.startswith("=====") or ln.startswith("-----"):
                color = CYAN
            draw_text_cells(draw, x, y, ln, fonts, color, bold=False)
        else:
            for txt, color, bold in segs:
                draw_text_cells(draw, x, y, txt, fonts, color, bold=bold)
                x += str_width(txt) * fonts.cell_w
        y += fonts.line_h

    # 光标
    draw.rectangle([pad_x, y + 2, pad_x + 10, y + fonts.line_h - 6], fill=(190, 195, 205))
    out_path.parent.mkdir(parents=True, exist_ok=True)
    img.save(out_path, "PNG", optimize=True)
    return out_path, len(wrapped)


def update_index(entry: dict):
    SHOT_ROOT.mkdir(parents=True, exist_ok=True)
    data = []
    if INDEX_FILE.exists():
        try:
            data = json.loads(INDEX_FILE.read_text(encoding="utf-8"))
        except Exception:
            data = []
    data = [d for d in data if d.get("file") != entry["file"]]
    data.append(entry)
    data.sort(key=lambda d: [int(x) if x.isdigit() else x for x in re.split(r"[.\-]", str(d.get("fig", "999")))])
    INDEX_FILE.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")


def run_in_node(node: str, cmd: str):
    """通过统一入口执行命令，兼容 NODE_RUNTIME=docker 与 ns 两种后端。"""
    env = os.environ.copy()
    env.setdefault("ROOT", str(ROOT))
    p = subprocess.run(
        ["bash", str(ROOT / "scripts" / "tools" / "node_exec_helper.sh"), node, cmd],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace", env=env
    )
    return p.returncode, strip_ansi(p.stdout)


def cmd_shot(args):
    rc, output = run_in_node(args.node, args.cmd)
    clean_out = output.rstrip("\n")
    prompt = f"[root@{args.node} ~]# "
    lines = [prompt + args.cmd]
    if clean_out:
        lines.extend(clean_out.split("\n"))
    if rc != 0:
        lines.append(f"[exit code: {rc}]")
    lines.append(prompt)
    text = "\n".join(lines)

    name = args.name
    if not name.startswith("step"):
        name = f"step{args.fig}-{name}" if args.fig else name
    png = SHOT_ROOT / args.dir / f"{name}.png"
    txt = LOG_ROOT / args.dir / f"{name}.txt"
    title = args.title or f"root@{args.node}: ~ — Hadoop 3.3.6 集群运维"
    stamp = dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    render_terminal(text, png, title, stamp)
    txt.parent.mkdir(parents=True, exist_ok=True)
    txt.write_text(text, encoding="utf-8")

    entry = {
        "fig": args.fig or "",
        "dir": args.dir,
        "file": str(png.relative_to(ROOT)),
        "log": str(txt.relative_to(ROOT)),
        "node": args.node,
        "caption": args.caption or "",
        "command": args.cmd,
        "exit_code": rc,
        "captured_at": stamp,
    }
    update_index(entry)
    print(f"saved {png.relative_to(ROOT)} (exit={rc}, lines={len(lines)})")
    if rc != 0 and not args.allow_fail:
        print(f"WARN: command exited {rc}; output:\n{clean_out[:800]}", file=sys.stderr)


def cmd_host(args):
    """在宿主机（仓库根目录）执行命令并渲染终端截图，用于展示容器化定义与校验。"""
    p = subprocess.run(["bash", "-lc", args.cmd], cwd=str(ROOT),
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    rc = p.returncode
    output = strip_ansi(p.stdout).rstrip("\n")
    host = subprocess.run(["hostname"], stdout=subprocess.PIPE, text=True).stdout.strip()
    prompt = f"[root@{host} hadoop-cluster-ops]# "
    lines = [prompt + args.cmd]
    if output:
        lines.extend(output.split("\n"))
    if rc != 0:
        lines.append(f"[exit code: {rc}]")
    lines.append(prompt)
    text = "\n".join(lines)
    name = args.name if args.name.startswith("step") else (f"step{args.fig}-{args.name}" if args.fig else args.name)
    png = SHOT_ROOT / args.dir / f"{name}.png"
    txt = LOG_ROOT / args.dir / f"{name}.txt"
    title = args.title or "Hadoop 集群运维 — 宿主机（容器化定义与工程校验）"
    stamp = dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    render_terminal(text, png, title, stamp, font_size=18)
    txt.parent.mkdir(parents=True, exist_ok=True)
    txt.write_text(text, encoding="utf-8")
    entry = {
        "fig": args.fig or "", "dir": args.dir, "file": str(png.relative_to(ROOT)),
        "log": str(txt.relative_to(ROOT)), "node": "host", "caption": args.caption or "",
        "command": args.cmd, "exit_code": rc, "captured_at": stamp,
    }
    update_index(entry)
    print(f"saved {png.relative_to(ROOT)} (exit={rc}, lines={len(lines)})")
    if rc != 0 and not args.allow_fail:
        print(f"WARN: command exited {rc}; output:\n{output[:800]}", file=sys.stderr)


def cmd_web(args):
    name = args.name
    if not name.startswith("step"):
        name = f"step{args.fig}-{name}" if args.fig else name
    png = SHOT_ROOT / args.dir / f"{name}.png"
    png.parent.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    stamp = dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    p = subprocess.run(
        ["bash", str(ROOT / "scripts" / "tools" / "web_shot.sh"), args.url, str(png),
         args.width, args.height],
        env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace"
    )
    if p.returncode != 0 or not png.exists():
        print(f"web shot failed rc={p.returncode}: {p.stdout[-1000:]}", file=sys.stderr)
        sys.exit(1)
    entry = {
        "fig": args.fig or "",
        "dir": args.dir,
        "file": str(png.relative_to(ROOT)),
        "log": "",
        "node": args.node or "web",
        "caption": args.caption or "",
        "command": f"GET {args.url}",
        "exit_code": 0,
        "captured_at": stamp,
    }
    update_index(entry)
    print(f"saved {png.relative_to(ROOT)} from {args.url}")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="mode", required=True)

    sp = sub.add_parser("shot")
    sp.add_argument("--fig", default="")
    sp.add_argument("--dir", required=True)
    sp.add_argument("--name", required=True)
    sp.add_argument("--node", required=True)
    sp.add_argument("--cmd", required=True)
    sp.add_argument("--caption", default="")
    sp.add_argument("--title", default="")
    sp.add_argument("--allow-fail", action="store_true")
    sp.set_defaults(func=cmd_shot)

    hp = sub.add_parser("host")
    hp.add_argument("--fig", default="")
    hp.add_argument("--dir", required=True)
    hp.add_argument("--name", required=True)
    hp.add_argument("--cmd", required=True)
    hp.add_argument("--caption", default="")
    hp.add_argument("--title", default="")
    hp.add_argument("--allow-fail", action="store_true")
    hp.set_defaults(func=cmd_host)

    wp = sub.add_parser("web")
    wp.add_argument("--fig", default="")
    wp.add_argument("--dir", required=True)
    wp.add_argument("--name", required=True)
    wp.add_argument("--url", required=True)
    wp.add_argument("--node", default="")
    wp.add_argument("--caption", default="")
    wp.add_argument("--width", default="1600")
    wp.add_argument("--height", default="1100")
    wp.set_defaults(func=cmd_web)

    args = ap.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()