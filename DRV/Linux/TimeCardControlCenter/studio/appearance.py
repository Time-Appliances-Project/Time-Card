# SPDX-License-Identifier: MIT
"""Shared desktop instrument styling."""

from pathlib import Path

from gi.repository import Gdk, GLib, Gtk

THEMES = {
    "Studio": ("#0c171e", "#12242d", "#071219", "#254550", "#d8edf2", "#6ce3d0"),
    "Midnight": ("#0c1424", "#17243e", "#0b1120", "#364b73", "#e3edf9", "#8dc1ff"),
    "High contrast": ("#000000", "#151515", "#000000", "#eeeeee", "#ffffff", "#ffff66"),
}
provider = Gtk.CssProvider()
location = Path(GLib.get_user_config_dir()) / "time-card-studio/theme"


def apply(name):
    base, panel, dark, line, text, mint = THEMES[name]
    css = f"""
    window, notebook, notebook > stack, notebook > header {{background: {base}; color:{text};}}
    notebook > header {{ border-bottom:1px solid {line}; }}
    notebook tab {{color:{text};padding:5px 12px;border:0;}}
    notebook tab:checked {{color:{mint}; box-shadow:inset 0 -3px {mint};}}
    button, entry, spinbutton {{background:{panel}; color:{text}; border:1px solid {line};
       border-radius:7px; padding:6px 10px;box-shadow:none;text-shadow:none;}}
    button:hover,button:checked {{color:{mint};border-color:{mint};}}
    button:disabled {{color:#84919b;}}
    treeview, textview text {{background:{dark};color:{text};}}
    treeview header button {{background:{panel};color:{mint};padding:8px 10px;}}
    treeview:selected {{background:{line};color:{text};}}
    .node {{padding:12px;background:{panel};color:{mint};font-weight:bold;}}
    .subtle {{color:{mint};padding:4px 8px;}}
    """
    provider.load_from_data(css.encode())


def initialize():
    Gtk.StyleContext.add_provider_for_screen(
        Gdk.Screen.get_default(), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
    )
    try:
        name = location.read_text().strip()
    except OSError:
        name = "Studio"
    apply(name if name in THEMES else "Studio")


def picker():
    choice = Gtk.ComboBoxText()
    for name in THEMES:
        choice.append(name, name)
    try:
        name = location.read_text().strip()
    except OSError:
        name = "Studio"
    choice.set_active_id(name if name in THEMES else "Studio")

    def changed(widget):
        name = widget.get_active_id()
        apply(name)
        location.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        location.write_text(name)

    choice.connect("changed", changed)
    return choice
