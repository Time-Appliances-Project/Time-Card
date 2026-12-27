# SPDX-License-Identifier: MIT
"""Native card operations with explicit device selection and review."""

import collections
import csv
import json
import math
import os
import threading
import time
from pathlib import Path

import lab_data as lab
import profiles
from appearance import picker
from card_agent import Agent
from clocks import Bridge
from gi.repository import Gdk, GLib, Gtk
from hardware import board, page, row
from main import button, choose, message
from service_lab import service_lab

ERRORS = (
    OSError,
    ValueError,
    TypeError,
    LookupError,
    ArithmeticError,
    csv.Error,
    RuntimeError,
    AttributeError,
)


def label(text):
    widget = Gtk.Label(label=text, xalign=0)
    widget.set_line_wrap(True)
    return widget


def console(window, options):
    from serial_lab import serial_lab

    window.set_default_size(1170, 790)
    root = page()
    window.add(root)
    cards = Gtk.ComboBoxText()
    book = Gtk.Notebook(scrollable=True)
    status = label("Scan for a card or use the offline tools.")
    history = collections.deque(maxlen=3600)
    audit = collections.deque(maxlen=500)
    state = {
        "agent": None,
        "busy": False,
        "data": None,
        "review": False,
        "closed": False,
    }
    mode = "Simulation" if options.demo else (options.ssh or "Local Linux")

    def note(text):
        status.set_text(str(text)[:250])

    def dispatch(operation, done):
        if state["busy"] or state["closed"]:
            return
        state["busy"] = True

        def finish(value, error):
            state["busy"] = False
            state["critical"] = False
            if state["closed"]:
                return
            try:
                if error:
                    state["review"] = False
                    clear_display()
                    note(error)
                else:
                    done(value)
            except ERRORS as exc:
                state["review"] = False
                note(exc)

        def run():
            try:
                if not state["agent"]:
                    state["agent"] = (
                        lab.Simulator()
                        if options.demo
                        else Bridge(options.ssh, options.bridge)
                        if options.ssh
                        else Agent(control=True)
                    )
                result = operation(state["agent"])
            except ERRORS as exc:
                if options.ssh and state["agent"] and isinstance(exc, OSError):
                    agent, state["agent"] = state["agent"], None
                    try:
                        agent.close()
                    except OSError:
                        pass
                GLib.idle_add(finish, None, str(exc) or "Connection lost")
            else:
                GLib.idle_add(finish, result, None)

        threading.Thread(target=run, daemon=True).start()

    def block_close(*_):
        if state["busy"] and state.get("critical"):
            note("Wait for hardware operations to finish before closing.")
            return True
        return False

    window.connect("delete-event", block_close)

    def closing(*_):
        state["closed"] = True
        if options.ssh and state["agent"]:
            state["agent"].close()

    window.connect("destroy", closing)
    satellites = {}
    record = Gtk.Button(label="Record")

    def stop_recording(*_):
        stream = state.pop("recording", None)
        if stream:
            try:
                stream.close()
            except OSError as exc:
                note(exc)
        record.set_label("Record")

    def record_click(*_):
        if state.get("recording"):
            stop_recording()
            return note("Recording saved.")
        data = state["data"]
        if not data:
            return note("Select a card first.")
        path = choose(window, True, "telemetry.jsonl")
        if not path or not state["data"] or data["service"] != state["data"]["service"]:
            return
        try:
            state["recording"] = Path(path).open("w", encoding="utf8", buffering=1)  # noqa: SIM115 - closed on stop, disconnect or exit
            record.set_label("Stop recording")
        except OSError as exc:
            note(exc)

    window.connect("destroy", stop_recording)
    record.connect("clicked", record_click)

    def add(title):
        panel = page()
        book.append_page(panel, Gtk.Label(label=title))
        return panel

    def scan():
        if state["busy"] or state["review"]:
            return
        cards.remove_all()

        def fill(devices):
            for device in devices:
                cards.append_text(device)
            if len(devices) == 1:
                cards.set_active(0)
            elif devices:
                note("Select a card to load its settings.")
            else:
                note(
                    "No ptp_ocp card found. Use Setup to check access, or open the offline tools."
                )

        dispatch(lambda a: a.call("cards"), fill)

    root.add(
        row(
            label(mode),
            picker(),
            cards,
            button("Rescan cards", scan),
            button("Read back", lambda: refresh()),
        )
    )
    root.pack_start(book, True, True, 0)
    status.get_style_context().add_class("subtle")
    root.add(status)
    monitor = add("Telemetry")
    nodes = {}
    ribbon = Gtk.Box(spacing=10, homogeneous=True)
    for name, index in [
        ("GNSS", 6),
        ("Clock", 1),
        ("Timing I/O", 2),
        ("FPGA", 3),
        ("Indicators", 4),
        ("Self-test", 5),
    ]:
        node = button(name, lambda target=index: book.set_current_page(target))
        node.get_style_context().add_class("node")
        nodes[name] = node
        ribbon.add(node)
    monitor.add(ribbon)
    metrics = label("")
    plot = Gtk.DrawingArea()
    metric = Gtk.ComboBoxText()
    standard = ["offset_ns", "bracket_ns", "raw_delta_ns"]
    names = standard.copy()
    for key in names:
        metric.append_text(key)
    metric.set_active(0)
    histogram = Gtk.CheckButton(label="Histogram")

    paused = Gtk.CheckButton(label="Freeze view")
    span = Gtk.ComboBoxText()
    for count in [30, 60, 120, 300, 900, 1800, 3600]:
        span.append(str(count), f"{count} samples")
    span.set_active(3)

    def freeze(widget):
        state["frozen"] = list(history) if widget.get_active() else None
        plot.queue_draw()

    def wheel(_, event):
        change = -1 if event.direction == Gdk.ScrollDirection.UP else 1
        if event.direction == Gdk.ScrollDirection.SMOOTH:
            change = -1 if event.delta_y < 0 else 1
        span.set_active(max(0, min(6, span.get_active() + change)))
        return True

    def inspect_point(area, x, y, keyboard, tooltip):
        points = state.get("visible")
        if not points or histogram.get_active():
            return False
        index = round(
            (len(points) - 1) * (x - 40) / max(1, area.get_allocated_width() - 80)
        )
        if not 0 <= index < len(points):
            return False
        stamp, reading = points[index]
        tooltip.set_text(f"{stamp}\n{metric.get_active_text()}    {reading:,}")
        return True

    paused.connect("toggled", freeze)
    span.connect("changed", lambda *_: plot.queue_draw())
    plot.add_events(Gdk.EventMask.SCROLL_MASK | Gdk.EventMask.SMOOTH_SCROLL_MASK)
    plot.connect("scroll-event", wheel)
    plot.set_has_tooltip(True)
    plot.connect("query-tooltip", inspect_point)

    def chart(area, ctx):
        w, h = area.get_allocated_width(), area.get_allocated_height()
        ctx.set_source_rgb(0.05, 0.09, 0.14)
        ctx.paint()
        key = metric.get_active_text()
        rows = state.get("frozen") if paused.get_active() else history
        state["visible"] = [
            (stamp, t[key])
            for stamp, t in list(rows)[-int(span.get_active_id()) :]
            if key in t
        ]
        pts = [v for _, v in state["visible"]]
        if not pts:
            metrics.set_text(
                "Waiting for " + key + "   •   UTC offset requires a TAI conversion."
            )
            return
        stats = lab.distribution(pts)
        metrics.set_text(
            f"{len(pts)} samples     "
            + "     ".join(f"{k}  {v:,.1f}" for k, v in stats.items())
        )
        low, high = min(pts), max(pts)
        gap = max(1, high - low)
        ctx.set_source_rgb(0.37, 0.88, 0.78)
        ctx.set_line_width(2)
        if histogram.get_active():
            bins = [0] * 32
            for p in pts:
                bins[min(31, (p - low) * 32 // gap)] += 1
            step = (w - 80) / 32
            for i, count in enumerate(bins):
                height = (h - 74) * count / max(bins)
                ctx.rectangle(40 + i * step, h - 40 - height, step - 2, height)
            ctx.fill()
        else:
            for i, value in enumerate(pts):
                ctx.line_to(
                    40 + i * (w - 80) / max(1, len(pts) - 1),
                    h - 40 - (value - low) * (h - 100) / gap,
                )
            ctx.stroke()
        ctx.set_font_size(14)
        ctx.move_to(24, 30)
        ctx.show_text(f"{key}    {low:,} to {high:,}")
        ctx.move_to(24, h - 14)
        ctx.show_text(
            "Value distribution"
            if histogram.get_active()
            else "Samples in capture order"
        )

    plot.connect("draw", chart)
    metric.connect("changed", lambda *_: plot.queue_draw())
    histogram.connect("toggled", lambda *_: plot.queue_draw())

    def export(kind):
        data = state["data"]
        if not data:
            return note("Select a card first.")
        path = choose(window, True, kind)
        if path:
            try:
                if kind.endswith(".zip"):
                    lab.bundle(path, data, list(history), list(audit))
                else:
                    Path(path).write_text(
                        profiles.windows_export(data)
                        if kind.endswith(".xml")
                        else lab.table(history)
                        if kind.endswith(".csv")
                        else json.dumps(list(history), indent=2)
                        if kind == "telemetry.json"
                        else json.dumps(lab.capture(data), indent=2)
                    )
                note(f"Saved {path}")
            except ERRORS as exc:
                note(exc)

    monitor.add(
        row(
            metric,
            histogram,
            span,
            paused,
            button("Export CSV", lambda: export("telemetry.csv")),
            button("JSON", lambda: export("telemetry.json")),
            record,
        )
    )
    monitor.add(metrics)
    monitor.pack_start(plot, True, True, 0)
    lists = {}

    def populate(view, items):
        model = view.get_model()
        if list(map(tuple, model)) == items:
            return
        model.clear()
        for item in items:
            model.append(item)

    def grid(box):
        view = Gtk.TreeView(model=Gtk.ListStore(str, str, str))
        for i, title in enumerate(("Setting", "Readback", "Access")):
            renderer = Gtk.CellRendererText()
            renderer.set_property("ypad", 7)
            renderer.set_property("xpad", 10)
            col = Gtk.TreeViewColumn(title, renderer, text=i)
            col.set_min_width([300, 420, 135][i])
            col.set_resizable(True)
            view.append_column(col)
        scroll = Gtk.ScrolledWindow()
        scroll.add(view)
        box.pack_start(scroll, True, True, 0)
        return view

    def review(key, value):
        target = cards.get_active_text()
        if not target or state["review"] or state["busy"]:
            return note("Wait for telemetry and select a device.")
        state["review"] = True

        def confirm(result):
            if (
                result.get("service") != target
                or target != cards.get_active_text()
                or result["field"] != key
                or not result["token"]
            ):
                raise ValueError("Review identity mismatch.")
            text = f"{mode}   •   {target}\n{key}\n{result['before']}  →  {result['after']}\n\nThis may change active timing signals. Check wiring and clock ownership before applying."
            if not message(window, text, True) or target != cards.get_active_text():
                state["review"] = False
                dispatch(lambda a: a.call("cancel"), lambda _: note("Cancelled"))
                return

            def applied(data):
                state["review"] = False
                audit.append((lab.utc(), "Verified " + key))
                show(data)
                note("Verified readback for " + key)

            state["critical"] = True
            dispatch(
                lambda a: a.call("apply", service=target, token=result["token"]),
                applied,
            )

        dispatch(
            lambda a: a.call("prepare", service=target, field=key, value=value), confirm
        )

    def edit(key):
        data = state["data"]
        if not data or key not in data["settings"]:
            return note("This field is read-only on the selected card or account.")
        spec = data["settings"][key]
        dialog = Gtk.Dialog(title="Configure " + key, transient_for=window, modal=True)
        dialog.add_button("Cancel", Gtk.ResponseType.CANCEL)
        dialog.add_button("Review", Gtk.ResponseType.OK)
        box = dialog.get_content_area()
        box.set_spacing(12)
        box.set_border_width(20)
        box.add(label("Current value   " + data["values"][key]))
        if spec.get("choices"):
            value = Gtk.ComboBoxText()
            for option in spec["choices"]:
                value.append_text(option)
            read = value.get_active_text
        else:
            box.add(
                label(spec.get("format") or "Allowed range   " + str(spec.get("range")))
            )
            value = Gtk.Entry()
            value.set_width_chars(40)
            read = value.get_text
        box.add(value)
        dialog.show_all()
        if dialog.run() == Gtk.ResponseType.OK:
            proposed = read()
            dialog.destroy()
            if proposed and data["service"] == cards.get_active_text():
                review(key, proposed)
        else:
            dialog.destroy()

    def panel(name, prefixes):
        tab = add(name)
        tab.add(
            label(
                "Double-click a configurable field to review a change. Only attributes exposed by the selected driver are listed."
            )
        )
        view = grid(tab)
        view.connect(
            "row-activated", lambda obj, path, _: edit(obj.get_model()[path][0])
        )
        lists[name] = (view, prefixes)

    panel("Clock & SMA", ("clock_", "sma", "gnss_sync", "utc_", "serialnum"))
    panel("Generators", ("gen", "freq"))
    panel(
        "FPGA engines",
        ("tod_", "nmea_", "irig_", "dcf_", "internal_", "external_", "optional_"),
    )
    panel("I2C & LEDs", ("LED/", "i2c/", "iio/", "hwmon/", "tty"))
    operations = add("Profiles & diagnostics")

    def open_profile():
        if not state["data"]:
            return note("Select a card first.")
        path = choose(window, title="Open a JSON or Windows XML profile")
        if not path:
            return
        try:
            if Path(path).stat().st_size > 65536:
                raise ValueError("Profile too large.")
            snapshot = state["data"]
            plan, omitted = profiles.load(Path(path).read_text(), snapshot)
        except ERRORS as exc:
            return note(exc)
        if not plan:
            return note("No changes. " + " • ".join(omitted))
        dialog = Gtk.Dialog(
            title="Select a profile change", transient_for=window, modal=True
        )
        dialog.add_button("Cancel", Gtk.ResponseType.CANCEL)
        dialog.add_button("Review selected change", Gtk.ResponseType.OK)
        dialog.add_button("Review all", 42)
        if omitted:
            dialog.get_content_area().add(label("\n".join(omitted)))
        choices = Gtk.ComboBoxText()
        for k, before, after in plan:
            choices.append_text(f"{k}     {before} → {after}")
        dialog.get_content_area().add(choices)
        choices.set_active(0)
        dialog.show_all()
        state["review"] = True
        response = dialog.run()
        selected = plan[choices.get_active()]
        state["review"] = False
        dialog.destroy()
        if response not in (42, Gtk.ResponseType.OK):
            return
        subset = plan if response == 42 else [selected]
        text = "\n".join(f"{k}    {a} → {b}" for k, a, b in subset)
        state["review"] = True
        yes = message(
            window,
            f"{snapshot['service']}\n{text}\n\nApply these changes? This can affect active timing. Studio will attempt to restore the original values if verification fails.",
            True,
        )
        state["review"] = False
        if not yes or snapshot["service"] != cards.get_active_text() or state["busy"]:
            return

        def applied(data):
            show(data)
            for key, _, _ in subset:
                audit.append((lab.utc(), "Profile verified " + key))
            note(f"Verified {len(subset)} settings.")

        state["critical"] = True
        dispatch(lambda a: profiles.transact(a, snapshot, subset), applied)

    operations.add(
        row(
            button("Save profile", lambda: export("settings.json")),
            button("Windows clock XML", lambda: export("reference.xml")),
            button("Compare profile", open_profile),
            button("Support bundle", lambda: export("diagnostics.zip")),
        )
    )
    diagnostics = grid(operations)
    serial_lab(add("Serial & GNSS"), window, options, satellites)
    tools = add("TGPIO & firmware")
    results = label("")
    period = Gtk.Entry(text="1000000000")

    delay = Gtk.Entry(text="0", width_chars=10)

    def pairs():
        path = choose(window, title="Paired timestamp CSV (start_ns,stop_ns)")
        if not path:
            return
        try:
            rows = lab.paired(path, int(period.get_text()), int(delay.get_text()))
            results.set_text(
                f"{len(rows)} pairs in ns   •   stop minus start minus cable delay\n"
                + "Absolute interval\n"
                + json.dumps(lab.distribution([r[2] for r in rows]))
                + "\nSigned phase\n"
                + json.dumps(lab.distribution([r[3] for r in rows]))
            )
            if message(
                window, "Save corrected intervals and signed phase as CSV?", True
            ):
                target = choose(window, True, "intervals.csv")
                if target:
                    with open(target, "w", newline="") as f:
                        writer = csv.writer(f)
                        writer.writerow(
                            ["start_ns", "stop_ns", "interval_ns", "phase_ns"]
                        )
                        writer.writerows(rows)
        except ERRORS as exc:
            results.set_text(str(exc))

    def check_file(image):
        path = choose(
            window,
            title="Validate OCPC image"
            if image
            else "Timestamp CSV (first column in ns)",
        )
        if not path:
            return
        try:
            data = state["data"]
            if image:
                device = (
                    tuple(int(data[key], 16) for key in ("vendor", "device"))
                    if data and not options.demo
                    else None
                )
                results.set_text(
                    lab.firmware(path, device)
                    + "\n"
                    + ("PCI matched" if device else "No hardware comparison")
                )
            else:
                points = lab.tdc(lab.replay(path), int(period.get_text()))
                results.set_text(
                    f"{len(points)} bipolar TDC samples in ns\n"
                    + json.dumps(lab.distribution(points), indent=2)
                )
        except ERRORS as exc:
            results.set_text(str(exc))

    tools.add(
        label(
            "Use Clocks & ports in the timing workspace for supported PHC timestamp inputs and periodic outputs."
        )
    )
    tools.add(
        row(
            label("Reference period (ns)"),
            period,
            button("Analyze timestamps", lambda: check_file(False)),
        )
    )
    tools.add(
        row(
            label("Stop cable delay (ns)"),
            delay,
            button("Analyze paired timestamps", pairs),
        )
    )
    tools.add(
        label(
            "FPGA firmware preflight checks the OCPC wrapper, PCI identity, size and CRC. This check never writes flash."
        )
    )
    tools.add(row(button("Verify image", lambda: check_file(True))))
    tools.add(results)
    setup = add("Setup")
    setup.add(
        label(
            "Linux device access\n\nUse the ptp_ocp kernel driver for a PCIe card. For local PHCs, connect the Snap ptp interface and check device file permissions. A Linux host agent can provide driver-backed controls over SSH."
        )
    )
    setup.add(
        label(
            "sudo snap connect time-card-studio:ptp\nsudo snap connect time-card-studio:hardware-observe\n\nFor temporary read-only access to individual PHCs use the matching command below. Access lasts until the ACL is removed or the node is recreated."
        )
    )
    for device in sorted(Path("/dev").glob("ptp[0-9]*")):
        if device.is_char_device() and device.name[3:].isdigit():
            setup.add(
                label(
                    f"{device}   "
                    + (
                        "Readable"
                        if os.access(device, os.R_OK)
                        else f"sudo setfacl -m u:$USER:r {device}"
                    )
                )
            )
    setup.add(
        label(
            "If no PHCs appear, check the loaded driver and Snap interfaces. Start a new session after changing access."
        )
    )

    service_update = service_lab(
        add("Service lab"), window, state, dispatch, options, note
    )

    motion = add("3D & vibration")
    replay = {}
    address = Gtk.ComboBoxText()
    for a in ("0x4a", "0x4b"):
        address.append_text(a)
    address.set_active(0)
    vibration = label("BNO08x   •   Channel 3")

    def capture():
        data = state["data"]
        if not data or state["busy"]:
            return note("Select a supported card first.")
        if not options.demo:
            state["review"] = True
            ok = message(
                window,
                f"{data['service']}   •   {address.get_active_text()}\nUse the dedicated idle BNO08x on mux channel 3? This enables rotation and linear acceleration for three seconds and disables these reports afterward.",
                True,
            )
            state["review"] = False
            if not ok:
                return
        addr = int(address.get_active_text(), 0)

        def captured(rows):
            if not state["data"] or data["service"] != state["data"]["service"]:
                return
            replay.update(
                rows=rows,
                frames=[r for r in rows if "quaternion" in r],
                started=time.monotonic(),
                source="Simulation" if options.demo else "Sensor",
            )
            readings = [math.hypot(*r["linear"]) for r in rows if "linear" in r]
            vibration.set_text(
                f"{len(replay['frames'])} rotations   •   "
                + (
                    f"Linear acceleration RMS {math.sqrt(sum(v * v for v in readings) / len(readings)):.4f} m/s²"
                    if readings
                    else "No linear samples"
                )
            )
            note("Replaying a completed capture.")

        state["critical"] = True
        note("Capturing BNO08x reports…")
        dispatch(
            lambda agent: agent.call("motion", service=data["service"], address=addr),
            captured,
        )

    def save_motion():
        if "rows" not in replay:
            return note("Capture orientation first.")
        path = choose(window, True, "motion.json")
        if path:
            try:
                Path(path).write_text(
                    json.dumps(
                        {"source": replay["source"], "samples": replay["rows"]},
                        indent=2,
                    )
                )
            except OSError as exc:
                note(exc)

    motion.add(
        row(
            address,
            button("Capture orientation", capture),
            button("Export motion", save_motion),
            vibration,
        )
    )
    motion.pack_start(board(replay), True, True, 0)

    def show(data):
        if not data or data.get("service") != cards.get_active_text():
            return
        state["data"] = data
        service_update(data)
        values = data["values"]
        for name, reading in [
            ("GNSS", values.get("gnss_sync", "Unavailable")),
            ("Clock", values.get("clock_source", "Unavailable")),
            (
                "Timing I/O",
                str(sum(k.endswith("/running") and v == "1" for k, v in values.items()))
                + " active",
            ),
            ("FPGA", values.get("tod_protocol", "Unavailable")),
            (
                "Indicators",
                str(sum(k.endswith("/brightness") for k in values)) + " LEDs",
            ),
            ("Self-test", "Check PHC" if "error" in data["timing"] else "PHC sampled"),
        ]:
            nodes[name].set_label(name + "\n" + reading[:18])
        sample = lab.channels(data)
        if satellites and (options.demo or time.monotonic() - satellites["at"] < 5):
            for key in ("visible", "used"):
                sample["Serial SV " + key] = satellites[key]
        if state.get("recording"):
            try:
                state["recording"].write(
                    json.dumps(
                        {
                            "utc": lab.utc(),
                            "mode": "simulation" if options.demo else "live",
                            "samples": sample,
                        }
                    )
                    + "\n"
                )
            except OSError as exc:
                stop_recording()
                note(exc)
        for name in sorted(sample):
            if name != "clock_ns" and name not in names:
                names.append(name)
                metric.append_text(name)
        history.append((lab.utc(), sample))
        plot.queue_draw()
        for view, prefixes in lists.values():
            populate(
                view,
                [
                    (k, v, "Configure" if k in data["settings"] else "Read only")
                    for k, v in sorted(data["values"].items())
                    if k.startswith(prefixes)
                ],
            )
        populate(
            diagnostics,
            [(k, str(v), "") for k, v in lab.report(data, list(history)).items()],
        )
        if len(history) == 1:
            note(
                f"{mode}   •   {data['pci']}   •   {data['timing'].get('error', 'Sampling PHC')}"
            )

    def refresh(*_):
        if state["closed"]:
            return False
        service = cards.get_active_text()
        if service and not state["review"] and not state["busy"]:
            dispatch(lambda a: a.call("inspect", service=service), show)
        return True

    def clear_display():
        stop_recording()
        for name, node in nodes.items():
            node.set_label(name)
        paused.set_active(False)
        metric.set_active(0)
        while len(names) > len(standard):
            names.pop()
            metric.remove(len(names))
        history.clear()
        audit.clear()
        state["data"] = None
        service_update({})
        replay.clear()
        vibration.set_text("BNO08x   •   Channel 3")
        for view, _ in lists.values():
            populate(view, [])
        populate(diagnostics, [])
        plot.queue_draw()

    def changed(*_):
        clear_display()
        refresh()

    cards.connect("changed", changed)
    GLib.timeout_add(1000, refresh)
    scan()
