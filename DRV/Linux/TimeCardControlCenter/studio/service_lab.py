# SPDX-License-Identifier: MIT
import json
from pathlib import Path

import device_ops
from gi.repository import Gtk
from hardware import row
from main import button, choose, message


def service_lab(panel, window, state, dispatch, options, note):
    def label(text):
        return Gtk.Label(label=text, xalign=0, wrap=True)

    def menu(items):
        box = Gtk.ComboBoxText()
        for item in items:
            box.append_text(item)
        box.set_active(0)
        return box

    bus = menu([])
    offset = Gtk.Entry(text="0", width_chars=6)
    size = Gtk.Entry(text="64", width_chars=5)
    mode = menu(["Hex", "ASCII", "Decimal", "Binary"])
    indicator = menu([])
    tuning = menu(["fine", "coarse"])
    target = Gtk.Entry(width_chars=8)
    image = Gtk.Entry(text="timecard.bin", width_chars=24)
    pane = Gtk.TextView(
        editable=False, monospace=True, wrap_mode=Gtk.WrapMode.WORD_CHAR
    )
    result = pane.get_buffer()

    def display(reply):
        result.set_text(
            reply if isinstance(reply, str) else json.dumps(reply, indent=2)
        )
        note(
            "Service lab   •   "
            + ("Simulation" if options.demo else (options.ssh or "Local Linux"))
        )

    last = {}

    def update(data):
        service = data.get("service")
        if service != last.get("service"):
            last.clear()
            last["service"] = service
            result.set_text("")
        for widget, prefix, suffix in [
            (bus, "i2c/", "/name"),
            (indicator, "LED/", "/multi_intensity"),
        ]:
            keys = sorted(
                k.split("/")[1]
                for k in data.get("values", {})
                if k.startswith(prefix) and k.endswith(suffix)
            )
            if last.get(prefix) != keys:
                widget.remove_all()
                for k in keys:
                    widget.append_text(k)
                widget.set_active(
                    keys.index("2-0050")
                    if options.demo and widget is bus and "2-0050" in keys
                    else 0
                )
                last[prefix] = keys

    def action(op, callback=display, warning=None, **params):
        svc = last.get("service")
        if not svc or state["busy"] or state["review"]:
            return note("Wait for the selected card.")
        if warning:
            state["review"] = True
            yes = message(window, f"{svc}\n{warning}", True)
            state["review"] = False
            if not yes or svc != last.get("service"):
                return

        def done(reply):
            if svc == last.get("service"):
                callback(reply)

        result.set_text("Waiting for host readback…")
        state["critical"] = op in ("flash", "adjust", "indicator", "save_coarse")
        dispatch(lambda a: a.call(op, service=svc, **params), done)

    def read():
        try:
            start, count = int(offset.get_text(), 0), int(size.get_text(), 0)
            node = bus.get_active_text()
            if not node:
                raise ValueError("No driver-backed I2C device selected.")
            fmt = mode.get_active_text()
            action(
                "bus_read",
                lambda b: display(
                    f"{node}    {len(b) // 2} bytes\n"
                    + device_ops.dump(bytes.fromhex(b), start, fmt)
                ),
                node=node,
                offset=start,
                length=count,
            )
        except ValueError as exc:
            note(exc)

    def led():
        channel = indicator.get_active_text()
        if channel:
            action(
                "indicator",
                warning=f"Cycle {channel} through three low-brightness channels and restore it? Pause other indicator controllers first.",
                channel=channel,
            )
        else:
            note("No multicolor indicator available.")

    def oscillator(reply):
        last["osc"] = reply
        display(reply)

    def adjust():
        key = tuning.get_active_text()
        try:
            prior = last["osc"][key]
            value = int(target.get_text())
            if not 0 <= value <= device_ops.BOUNDS[key]:
                raise ValueError
        except (KeyError, ValueError):
            return note(
                f"Read the clock first and enter 0 to {device_ops.BOUNDS[key]}."
            )
        action(
            "adjust",
            oscillator,
            warning=f"Change mRO-50 {key} from {prior} to {value}? This alters the clock frequency.",
            field=key,
            before=prior,
            value=value,
        )

    def persist():
        if "osc" not in last:
            return note("Read the mRO-50 first.")
        prior = last["osc"]["coarse"]

        def submitted(reply):
            last.pop("osc", None)
            display(reply)

        action(
            "save_coarse",
            submitted,
            warning=f"Save the current mRO-50 coarse value {prior} in nonvolatile memory? This changes startup behavior. Do this only after calibration.",
            before=prior,
        )

    capacity = menu(["256", "512"])

    def backup():
        count = int(capacity.get_active_text())

        def write(reply):
            raw = bytes.fromhex(reply)
            if len(raw) != count:
                raise ValueError("Incomplete ART EEPROM read.")
            path = choose(
                window,
                True,
                "simulation-eeprom.bin" if options.demo else "art-eeprom.bin",
            )
            if path:
                Path(path).write_bytes(raw)
                display(
                    f"Saved {len(raw)} bytes. This file may contain board identifiers."
                )

        action("art_eeprom", write, size=count)

    def rehearse():
        path = choose(
            window, title="Rehearse flash and readback with a local OCPC image"
        )
        if path:
            dispatch(lambda _: device_ops.rehearse(Path(path)), display)

    def reviewed(spec):
        token = spec.pop("token")
        display(spec)
        dialog = Gtk.Dialog(
            title="Confirm FPGA programming", modal=True, transient_for=window
        )
        dialog.add_button("Cancel", Gtk.ResponseType.CANCEL)
        dialog.add_button("Program and verify", Gtk.ResponseType.OK)
        content = dialog.get_content_area()
        content.set_border_width(20)
        content.add(
            label(
                f"{spec['image']}\nHost {options.ssh or 'local'}   PCI {spec['pci']}   {spec['mtd']}   offset {spec['start']:#x}\nSHA-256 {spec['sha256']}\n\nProgramming is irreversible. Check board revision, image provenance and power.\nKeep Studio connected until readback completes. Enter the PCI address to proceed."
            )
        )
        confirm = Gtk.Entry()
        content.add(confirm)
        dialog.show_all()
        state["review"] = True
        accepted = (
            dialog.run() == Gtk.ResponseType.OK and confirm.get_text() == spec["pci"]
        )
        dialog.destroy()
        state["review"] = False
        if accepted:
            action("flash", token=token)

    panel.add(
        label(
            "I2C devices   •   Select the kernel bus and address, including mux child buses. Read up to 256 bytes."
        )
    )
    panel.add(
        row(
            bus,
            label("Offset"),
            offset,
            label("Bytes"),
            size,
            mode,
            button("Read window", read),
        )
    )
    panel.add(row(label("Indicators"), indicator, button("Test and restore", led)))
    panel.add(
        row(
            button("Read mRO-50", lambda: action("oscillator", oscillator)),
            tuning,
            target,
            button("Review adjustment", adjust),
        )
    )
    panel.add(
        row(
            button("Save coarse", persist),
            label("ART EEPROM bytes"),
            capacity,
            button("Export EEPROM", backup),
        )
    )
    panel.add(
        label(
            "Firmware   •   Rehearse with a local file. Host programming requires a staged OCPC image in /lib/firmware/time-card-studio on the timing host."
        )
    )
    flash = button(
        "Review host image", lambda: action("review_flash", name=image.get_text())
    )
    flash.set_sensitive(not options.demo)
    panel.add(row(button("Rehearse only", rehearse), image, flash))
    scroll = Gtk.ScrolledWindow()
    scroll.add(pane)
    panel.pack_start(scroll, True, True, 0)
    return update
