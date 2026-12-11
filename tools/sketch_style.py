"""Shared hand-drawn look for the diagrams (make_diagrams.py) and charts (make_charts.py).

Every figure gets its own soft paper background, so it reads the same on GitHub's light
and dark themes. Text is saved as outlines (svg.fonttype = "path"), so an SVG never
depends on a font being installed where it is viewed.
"""
import re
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

PAPER = "#fbf6e9"   # figure background
INK = "#2b2b2b"     # lines and text
EDGE = "#d9cfb8"    # paper border
# Soft colours that stay readable on the paper background.
COLORS = {
    "blue": "#3b6fb6",
    "orange": "#e07b39",
    "green": "#3f9b5a",
    "red": "#c8453c",
    "purple": "#7a5ba6",
    "teal": "#2f8f8f",
    "yellow": "#e3b23c",
    "grey": "#8a8a8a",
}
FILL = {  # light fills for boxes
    "blue": "#dbe7f6",
    "orange": "#fbe3d0",
    "green": "#d9efdf",
    "red": "#f6d6d3",
    "purple": "#e6def2",
    "teal": "#d3ecec",
    "yellow": "#f8ecc9",
    "grey": "#ebe7de",
}
# Handwriting fonts first (matplotlib's xkcd list); DejaVu Sans ships with matplotlib, so
# there is always a fallback. The published figures were drawn with Comic Sans MS.
FONTS = ["xkcd", "xkcd Script", "Comic Neue", "Comic Sans MS", "DejaVu Sans"]


def setup():
    """Call once before drawing. Returns the xkcd context manager to draw inside."""
    plt.rcParams.update({
        "svg.fonttype": "path",
        "svg.hashsalt": "routeshaping",  # stable ids, so rebuilt SVGs only change when the drawing does
        "font.family": FONTS,
        "figure.facecolor": PAPER,
        "axes.facecolor": PAPER,
        "savefig.facecolor": PAPER,
        "axes.edgecolor": INK,
        "text.color": INK,
        "axes.labelcolor": INK,
        "xtick.color": INK,
        "ytick.color": INK,
    })
    import logging
    logging.getLogger("matplotlib.font_manager").setLevel(logging.ERROR)  # missing-font notices
    ctx = plt.xkcd(scale=1.0, length=120, randomness=2)  # sets its own font list
    plt.rcParams["font.family"] = FONTS
    return ctx


def save(fig, path_no_ext, dpi=150):
    """Write <path>.svg and <path>.png with a thin paper border and no metadata."""
    fig.patch.set_edgecolor(EDGE)
    fig.patch.set_linewidth(2)
    fig.savefig(f"{path_no_ext}.svg", metadata={"Date": None, "Creator": None}, bbox_inches="tight", pad_inches=0.25)
    fig.savefig(f"{path_no_ext}.png", dpi=dpi, metadata={"Software": None}, bbox_inches="tight", pad_inches=0.25)
    plt.close(fig)
    # The hand-drawn wobble puts a vertex every point, written with 6 decimals. Path
    # coordinates rounded to 0.1 pt (invisible) cut the SVG to about half.
    svg = Path(f"{path_no_ext}.svg")
    num = re.compile(r"(-?\d+\.\d)\d+")
    svg.write_text(re.sub(r' d="[^"]*"', lambda m: re.sub(r"\s+", " ", num.sub(r"\1", m.group(0))), svg.read_text()))
