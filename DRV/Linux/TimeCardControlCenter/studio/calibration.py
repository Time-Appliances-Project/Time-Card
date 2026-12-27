# SPDX-License-Identifier: MIT
import csv
import threading
from pathlib import Path

from clocks import Bridge, fit, load, local_sample, save, validate
from gi.repository import GLib, Gtk
from main import button, choose, message


def calibration(window, options):
    window.set_default_size(1100, 680)
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10, margin=18)
    window.add(box)
    state = {"series": {}, "busy": False, "report": None}
    cancel = threading.Event()
    select = Gtk.ComboBoxText()
    status = Gtk.Label(
        label="Local PHC comparisons use CLOCK_MONOTONIC_RAW as reference. No clock adjustments.",
        xalign=0,
    )
    status.set_line_wrap(True)
    stats = Gtk.Label(xalign=0)
    graph = Gtk.DrawingArea()

    def draw(widget, ctx):
        w, h = widget.get_allocated_width(), widget.get_allocated_height()
        ctx.set_source_rgb(0.05, 0.085, 0.125)
        ctx.paint()
        ctx.set_font_size(13)
        points = state["series"].get(select.get_active_text(), [])
        if len(points) < 2:
            ctx.set_source_rgb(0.7, 0.79, 0.87)
            ctx.move_to(42, 65)
            ctx.show_text(
                "Compare a local clock, open a phase CSV or start a Windows GNSS capture."
            )
            return
        ys = [pt[1] for pt in points]
        low, high = min(ys) - 1, max(ys) + 1
        for j in range(6):
            y = 30 + j * (h - 80) / 5
            ctx.set_source_rgb(0.15, 0.21, 0.29)
            ctx.move_to(132, y)
            ctx.line_to(w - 24, y)
            ctx.stroke()
            ctx.set_source_rgb(0.7, 0.79, 0.87)
            ctx.move_to(12, y + 4)
            ctx.show_text(f"{high - j * (high - low) / 5:,.1f} ns")
            ctx.move_to(125 + j * (w - 178) / 5, h - 16)
            ctx.show_text(f"{points[-1][0] * j / 5:.1f} s")
        ctx.set_source_rgb(0.3, 0.88, 0.78)
        ctx.set_line_width(2)
        ctx.new_path()
        for t, v in points:
            ctx.line_to(
                132 + t / points[-1][0] * (w - 156),
                30 + (high - v) / (high - low) * (h - 80),
            )
        ctx.stroke()

    graph.connect("draw", draw)

    def update(*_):
        name = select.get_active_text()
        points = state["series"].get(name, [])
        if len(points) >= 2:
            ppm, rms = fit(points)
            stats.set_text(
                f"{name}     {ppm:+.6f} ppm     {ppm * 86.4:+.3f} ms/day     RMS {rms:.2f} ns     {len(points)} samples"
            )
        else:
            stats.set_text("Phase relative to first sample")
        graph.queue_draw()

    select.connect("changed", update)

    def show(series, label, report=None):
        old = select.get_active_text()
        state.update(series=series, report=report)
        if list(series) != state.get("keys"):
            state["keys"] = list(series)
            select.remove_all()
            for name in series:
                select.append_text(name)
            select.set_active(list(series).index(old) if old in series else 0)
        status.set_text(label)
        update()

    def read():
        path = choose(window, title="Open Windows or macOS calibration CSV")
        if path:
            try:
                show(
                    load(path),
                    "Imported phase measurements   •   Recomputed fit   •   "
                    + Path(path).name,
                )
            except (
                OSError,
                ValueError,
                LookupError,
                TypeError,
                RuntimeError,
                ArithmeticError,
                AttributeError,
                csv.Error,
            ) as exc:
                message(window, str(exc))

    def export():
        if not state["series"]:
            return
        path = choose(window, True, "phase.csv")
        if path:
            try:
                with open(path, "w", newline="") as stream:
                    if state["report"]:
                        save(stream, state["report"])
                    else:
                        writer = csv.writer(stream)
                        writer.writerow(["clock", "elapsed_s", "phase_ns"])
                        for name, rows in state["series"].items():
                            writer.writerows((name, *p) for p in rows)
            except OSError as exc:
                message(window, str(exc))

    actions = Gtk.Box(spacing=8)
    local = Gtk.ComboBoxText()
    for path in sorted(Path("/dev").glob("ptp[0-9]*")):
        local.append_text(str(path))
    local.set_active(0)
    duration = Gtk.ComboBoxText()
    for value in ("60", "120", "300"):
        duration.append_text(value)
    duration.set_active(0)

    def run(task):
        if state["busy"]:
            return
        cancel.clear()
        state["busy"] = True
        actions.set_sensitive(False)
        stop.set_sensitive(True)

        def done(text):
            actions.set_sensitive(True)
            state["busy"] = False
            stop.set_sensitive(False)
            status.set_text(text)

        def worker():
            try:
                text = task()
            except (
                OSError,
                ValueError,
                LookupError,
                TypeError,
                RuntimeError,
                ArithmeticError,
                AttributeError,
                csv.Error,
            ) as error:
                text = str(error)
            GLib.idle_add(done, text)

        threading.Thread(target=worker, daemon=True).start()

    def compare():
        path = local.get_active_text()
        if not path:
            message(
                window,
                "No PHC visible. Check kernel drivers, device permissions and the Snap ptp connection.",
            )
            return
        seconds = int(duration.get_active_text())

        def worker():
            with open(path, "rb", buffering=0) as clock:
                t0, v0 = local_sample(clock.fileno())
                points = [(0, 0)]
                while points[-1][0] < seconds and not cancel.wait(1):
                    t, v = local_sample(clock.fileno())
                    points.append(((t - t0) / 1e9, v - v0))
                    GLib.idle_add(
                        show,
                        {path: points.copy()},
                        "PHC minus MONOTONIC_RAW   •   Read-only measurement",
                    )
            return (
                "Stopped"
                if cancel.is_set()
                else "PHC minus MONOTONIC_RAW   •   Complete   •   No GNSS qualification"
            )

        run(worker)

    def remote():
        seconds = int(duration.get_active_text())
        status.set_text("Connecting to " + options.ssh)

        def worker():
            bridge = Bridge(options.ssh, options.bridge)
            try:
                cards = bridge.call("snapshot")["cards"]
                answer = []
                ready = threading.Event()

                def select_cards():
                    dialog = Gtk.Dialog(
                        title="Select hardware", transient_for=window, modal=True
                    )
                    dialog.add_button("Cancel", Gtk.ResponseType.CANCEL)
                    dialog.add_button("Review", Gtk.ResponseType.OK)
                    refs = Gtk.ComboBoxText()
                    targets = Gtk.ComboBoxText()
                    targets.append("none", "No X1 comparison")
                    for card in cards:
                        title = (
                            f"{card['name']}  {card.get('serial', '')}  ({card['id']})"
                        )
                        refs.append(card["id"], title)
                        targets.append(card["id"], title)
                    targets.set_active(0)
                    for title, combo in [
                        ("WiWi GNSS reference", refs),
                        ("ADVA X1 PTM", targets),
                    ]:
                        dialog.get_content_area().add(Gtk.Label(label=title, margin=8))
                        dialog.get_content_area().add(combo)
                    dialog.show_all()
                    if dialog.run() == Gtk.ResponseType.OK and refs.get_active_id():
                        answer.extend([refs.get_active_id(), targets.get_active_id()])
                    dialog.destroy()
                    ready.set()

                GLib.idle_add(select_cards)
                ready.wait()
                if not answer or cancel.is_set():
                    return "Cancelled before capture"
                ref, target = answer
                review = bridge.review(ref, target, seconds)
                ready.clear()

                def confirm():
                    answer.append(
                        message(
                            window,
                            options.ssh
                            + "\n"
                            + review["summary"]
                            + "\n"
                            + review["detail"],
                            True,
                        )
                    )
                    ready.set()

                GLib.idle_add(confirm)
                ready.wait()
                if not answer[-1] or cancel.is_set():
                    return "Cancelled before capture"
                if not bridge.call("apply", service=ref, token=review["token"]).get(
                    "started"
                ):
                    raise ValueError("Capture did not start.")
                for _ in range(seconds + 30):
                    stopped = cancel.wait(1)
                    data = bridge.call(
                        "calibration-stop" if stopped else "calibration-status"
                    )
                    if data.get("cancelled"):
                        return "Capture cancelled. Verify channel state on the host."
                    report = data.get("report")
                    if report:
                        series = validate(report, seconds, target != "none")
                        label = f"{report['State']}   •   {report['Edges']} edges   •   {report['Fixes']} fixes   •   {report['PtmPairs']} PTM pairs"
                        if report["Finished"]:
                            GLib.idle_add(
                                show, series, label + "   •   Channel restored", report
                            )
                            return label + "   •   Channel restored"
                        GLib.idle_add(show, series, label)
                    if stopped:
                        break
                raise TimeoutError(
                    "No final report. Check channel restoration on host."
                )
            finally:
                bridge.close()

        run(worker)

    for widget in [
        button("Open phase CSV", read),
        local,
        button("Compare PHC", compare),
        Gtk.Label(label="Seconds"),
        duration,
    ]:
        actions.add(widget)
    if options.ssh:
        actions.add(button("Capture WiWi GNSS", remote))
    actions.add(button("Export CSV", export))
    box.pack_start(actions, False, False, 0)
    row = Gtk.Box(spacing=14)
    stop = button("Stop", cancel.set)
    stop.set_sensitive(False)
    row.add(select)
    row.add(stats)
    row.pack_end(stop, False, False, 0)
    box.pack_start(row, False, False, 0)
    box.pack_start(graph, True, True, 0)
    box.pack_end(status, False, False, 0)

    def closing(*_):
        if state["busy"]:
            cancel.set()
            status.set_text("Stopping capture. Wait for the host before closing.")
            return True
        return False

    window.connect("delete-event", closing)
    if options.csv:
        show(load(options.csv), "Imported phase measurements   •   Recomputed fit")
