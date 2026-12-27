# SPDX-License-Identifier: MIT
"""Dialogs for receiver settings and Linux UART options."""

import time

import ubx_config as cfg
from gi.repository import Gtk
from hardware import row
from main import button, message


def selection(options):
    widget = Gtk.ComboBoxText()
    for text in options:
        widget.append_text(text)
    widget.set_active(0)
    return widget


def configuration(window, state, transmit, render):
    decoder = state["decoder"]

    def active():
        return decoder is state["decoder"] and state["fd"] is not None

    if not active():
        return message(window, "Open a local configuration-database receiver first.")
    dialog = Gtk.Dialog(
        title="Receiver configuration", transient_for=window, modal=True
    )
    dialog.add_button("Close", Gtk.ResponseType.CLOSE)
    box = dialog.get_content_area()
    box.set_border_width(16)
    box.set_spacing(10)
    group = selection(cfg.GROUPS)
    note = Gtk.Label(
        label="Read the selected group from RAM before editing.", xalign=0, wrap=True
    )
    grid = Gtk.Grid(column_spacing=12, row_spacing=6)
    persist = Gtk.CheckButton(label="Also write battery-backed RAM and flash")
    fields = {}
    cache = {}

    def read():
        if not active():
            return note.set_text("Disconnected")
        if not message(
            dialog,
            "Poll " + group.get_active_text() + " on " + state["source"] + "?",
            True,
        ):
            return
        if not active():
            return
        cache.clear()
        try:
            decoder.config = None
            transmit(cfg.poll(group.get_active_text()))
            note.set_text("Waiting for a configuration reply…")
        except OSError as exc:
            note.set_text(str(exc))

    def edit(*_):
        cache.clear()
        decoder.config = None
        fields.clear()
        for child in grid.get_children():
            grid.remove(child)
        for i, (title, key, lo, hi) in enumerate(cfg.GROUPS[group.get_active_text()]):
            widget = Gtk.Entry(width_chars=14)
            widget.set_tooltip_text(f"{lo} to {hi}")
            fields[key] = widget
            grid.attach(Gtk.Label(label=title, xalign=0), 2 * (i // 6), i % 6, 1, 1)
            grid.attach(widget, 2 * (i // 6) + 1, i % 6, 1, 1)
        grid.show_all()
        note.set_text(
            "Read the group before editing. "
            + {
                "Position": "Mode 0 off, 1 survey, 2 fixed. Accuracy in 0.1 mm. Use the coordinate helper for fixed mode.",
                "Signals": "Use 1 to enable, 0 to disable.",
                "Time pulse": "Use period mode 0 and length mode 1.",
                "Navigation": "Enter a receiver-supported model and time reference.",
            }[group.get_active_text()]
        )

    def reply():
        if not active():
            return False
        if (
            decoder.config
            and decoder.config != cache.get("read")
            and decoder.config[0].keys() == fields.keys()
        ):
            cache["read"] = decoder.config
            expected = cache.pop("expected", None)
            for k, v in decoder.config[0].items():
                fields[k].set_text(str(v))
            note.set_text(
                (
                    "RAM readback verified"
                    if expected == decoder.config[0]
                    else "RAM readback differs"
                )
                if expected
                else "Current RAM values"
            )
        if cache.get("expected") and time.monotonic() > cache["limit"]:
            cache.clear()
            note.set_text("Unconfirmed. Read the group again.")
        return True

    def apply():
        try:
            if not active() or not cache.get("read"):
                raise ValueError("Read this group first.")
            baseline = cache["read"]
            final = {k: int(w.get_text()) for k, w in fields.items()}
            changes = {k: v for k, v in final.items() if v != baseline[0][k]}
            if not changes:
                raise ValueError("No changes.")
            name = group.get_active_text()
            persistent = persist.get_active()
            cfg.configure(name, changes, baseline, persistent)
            plan = "\n".join(
                f"{cfg.FIELDS[k][0]}   {baseline[0][k]} → {v}"
                for k, v in changes.items()
            )
            destination = "RAM, battery backup and flash" if persistent else "RAM"
            if not message(
                dialog,
                f"{state['source']}   •   {destination}\n{plan}\nThis can change timing, position and active outputs. Continue?",
                True,
            ):
                return
            if not active() or decoder.config != baseline:
                raise ValueError("Receiver changed.")
            packet = cfg.configure(name, changes, baseline, persistent)
            decoder.config = None
            cache.clear()
            cache.update(expected=final, limit=time.monotonic() + 4)
            transmit(packet)
        except (ValueError, OSError) as exc:
            note.set_text(str(exc))

    group.connect("changed", edit)
    box.add(row(group, button("Read group", read), persist))
    box.add(grid)
    coords = [
        Gtk.Entry(width_chars=12, placeholder_text=name)
        for name in ("Latitude °", "Longitude °", "Height m")
    ]

    def convert():
        try:
            if group.get_active_text() != "Position":
                raise ValueError("Select Position first.")
            for k, x in cfg.coordinates(*(w.get_text() for w in coords)).items():
                fields[k].set_text(str(x))
            fields[0x20030002].set_text("1")
            fields[0x20030001].set_text("2")
        except ValueError as e:
            note.set_text(str(e))

    box.add(row(*coords, button("Fill fixed position", convert)))
    box.add(note)
    box.add(button("Review changes", apply))
    edit()
    dialog.show_all()
    from gi.repository import GLib

    timer = GLib.timeout_add(150, reply)
    dialog.run()
    if active():
        GLib.source_remove(timer)
    dialog.destroy()
    render()
