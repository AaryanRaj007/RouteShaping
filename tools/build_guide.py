"""Build the guide PDF, docs/RouteShaping_Guide.pdf, from the Markdown in this repository.

    python/.venv/bin/python tools/build_guide.py

Needs pandoc (https://pandoc.org) and two Python packages: typst (the Typst compiler,
self-contained) and pypdf (pip install typst pypdf). The README and the docs are joined in
a fixed order, turned into Typst by pandoc (formulas included), compiled to PDF, and given
clean document properties: no dates, no local paths.
"""
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "docs/RouteShaping_Guide.pdf"
TITLE = "RouteShaping: the guide"
AUTHOR = "[YOUR NAME]"

# (file, chapter title); the README is split into its own sections.
CHAPTERS = [
    ("README.md", None),
    ("docs/SETUP.md", None),
    ("docs/REWARD_DESIGN.md", None),
    ("docs/BRAIN.md", None),
    ("docs/DATA_FORMAT.md", None),
    ("python/swarm_data_readme.md", "Swarm data, in full"),
    ("docs/PHYSICS.md", None),
    ("docs/HOW_TO_MAKE_YOUR_OWN.md", None),
    ("docs/TROUBLESHOOTING.md", None),
    ("docs/GLOSSARY.md", None),
    ("docs/CITATIONS.md", None),
    ("THIRD_PARTY.md", "Licenses"),
    ("NOTICE", None),
    ("LICENSE", None),
]
EXTRA_FIGURES = [  # figures the docs don't already show, with captions
    ("assets/charts/success_rate.png", "Summit rate during training, per run."),
    ("assets/charts/record_history.png", "Training records over time."),
    ("assets/charts/reward_terms_v1_v2.png", "Reward terms over training: v1 (stuck) against v2."),
    ("assets/charts/map.png", "The mountain from above: planned lines and record laps."),
    ("assets/charts/back_edge_effect.png", "Lap time against start position in the start box (swarm)."),
    ("assets/charts/eval_noise.png", "Evaluation noise."),
]

TYPST_HEADER = r"""
#set page(paper: "a4", margin: (x: 16mm, y: 18mm), numbering: "1")
#set text(size: 10pt)
#set par(justify: false)
#show heading.where(level: 1): it => { pagebreak(weak: true); block(below: 1em, text(size: 20pt, fill: rgb("#c0602a"), it.body)) }
#show heading.where(level: 2): set text(fill: rgb("#3b6fb6"))
#show raw.where(block: true): block.with(fill: rgb("#f6f4ee"), inset: 6pt, radius: 3pt, width: 100%)
#show raw: set text(size: 8pt)
#show table: set text(size: 8.5pt)
#show figure: set block(breakable: false)
#set table(stroke: 0.5pt + rgb("#bbbbbb"))
"""


def chapter(path, title):
    text = (ROOT / path).read_text()
    base = (ROOT / path).parent
    if path in ("NOTICE", "LICENSE"):
        return f"# {path.title()}\n\n```text\n{text}\n```\n"

    def fix_img(m):  # image paths relative to the repository root
        alt, src = m.group(1), m.group(2)
        if src.startswith("http"):
            return m.group(0)
        p = (base / src).resolve().relative_to(ROOT)
        if p.suffix == ".svg" and p.with_suffix(".png").exists():
            p = p.with_suffix(".png")  # print the PNG twins: same drawing, smaller PDF
        return f"![{alt}](/{p})"

    text = re.sub(r"!\[([^\]]*)\]\(([^)\s]+)\)", fix_img, text)
    text = re.sub(r"(?<!!)\[([^\]]+)\]\((?!http)[^)]+\)", r"\1", text)  # local links: keep the words
    if path == "README.md":
        text = re.sub(r"^# RouteShaping\n", "# Overview\n", text, flags=re.M)
    elif title:
        text = re.sub(r"^# .*\n", f"# {title}\n", text, count=1, flags=re.M)
    return text


def main():
    if not shutil.which("pandoc"):
        sys.exit("pandoc not found: https://pandoc.org/installing.html")
    import typst
    from pypdf import PdfReader, PdfWriter

    parts = []
    for path, title in CHAPTERS:
        parts.append(chapter(path, title))
    figs = "\n\n".join(f"![{c}](/{p})" for p, c in EXTRA_FIGURES)
    parts.insert(len(parts) - 3, "# More charts\n\nEvery chart is drawn from the files in `results/` by "
                 f"`tools/make_charts.py`.\n\n{figs}\n")  # after the citations, before the licenses
    md = "\n\n".join(parts)
    build = ROOT / ".guide_build"  # inside the repository: Typst only reads files under its root
    build.mkdir(exist_ok=True)
    try:
        (build / "guide.md").write_text(md)
        (build / "header.typ").write_text(TYPST_HEADER)
        cover = ('#align(center)[#v(45mm) #text(size: 36pt, weight: "bold")[RouteShaping] #v(6mm) '
                 '#text(size: 13pt)[Route-shaped rewards, personal-best memory and swarm data collection '
                 'for training a PPO agent to drive a monster truck up a procedural mountain in Godot 4.] '
                 '#v(10mm) #image("/assets/diagrams/pipeline.png", width: 100%) #v(8mm) '
                 '#text(size: 12pt)[' + AUTHOR.replace("[", "\\[").replace("]", "\\]") + ']] #pagebreak()')
        (build / "cover.typ").write_text(cover)
        subprocess.run(["pandoc", "guide.md", "-f", "gfm+tex_math_dollars", "-t", "typst", "-s", "--toc",
                        "--toc-depth=2", "-H", "header.typ", "-B", "cover.typ",
                        "--metadata", "toc-title=Contents", "-o", "guide.typ"], check=True, cwd=build)
        raw = build / "raw.pdf"
        typst.compile(str(build / "guide.typ"), output=str(raw), root=str(ROOT))
        reader = PdfReader(raw)
        writer = PdfWriter()
        writer.append(reader)
        writer.metadata = None  # drop the compiler's own properties and dates
        writer.add_metadata({"/Title": TITLE, "/Author": AUTHOR,
                             "/Subject": "Training a PPO agent to drive a monster truck up a mountain in Godot 4",
                             "/Keywords": "godot, reinforcement learning, PPO, stable-baselines3, reward shaping",
                             "/Creator": "tools/build_guide.py", "/Producer": "pandoc + typst + pypdf"})
        OUT.parent.mkdir(exist_ok=True)
        with open(OUT, "wb") as f:
            writer.write(f)
    finally:
        if os.environ.get("KEEP_GUIDE_BUILD") is None:
            shutil.rmtree(build, ignore_errors=True)
    print(f"wrote {OUT.relative_to(ROOT)} ({OUT.stat().st_size // 1024} KB, {len(PdfReader(OUT).pages)} pages)")


if __name__ == "__main__":
    main()
