# SPDX-License-Identifier: MIT
"""Linux hardware instruments, with explicit sources and no startup writes."""

import json
import math
import socket
import struct
import threading
import time
from pathlib import Path

import cairo
import pose
from clocks import Bridge
from gi.repository import Gdk, GdkPixbuf, GLib, Gtk
from main import ROOT, button, message


def row(*items):
    bar = Gtk.Box(spacing=10, margin=8)
    for item in items:
        bar.add(item)
    return bar


def page():
    return Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, margin=10)


def monitor(panel, start, operation, deliver):
    """At most one bounded request per visible instrument."""
    state = {"pending": False}

    def request():
        if not panel.get_mapped() or state["pending"]:
            return True
        state["pending"] = True

        def done(value, error):
            state["pending"] = False
            if panel.get_mapped():
                deliver(value, error)

        def worker():
            try:
                value = operation()
            except (
                OSError,
                ValueError,
                LookupError,
                TypeError,
                RuntimeError,
                ArithmeticError,
                AttributeError,
            ) as error:
                GLib.idle_add(done, None, str(error))
            else:
                GLib.idle_add(done, value, None)

        threading.Thread(target=worker, daemon=True).start()
        return True

    panel.connect("map", lambda *_: request())
    GLib.timeout_add_seconds(start, request)


def gps_sky():
    with socket.create_connection(("127.0.0.1", 2947), 2) as sock:
        sock.sendall(b'?WATCH={"enable":true,"json":true};\n')
        with sock.makefile("rb") as stream:
            for _ in range(24):
                msg = json.loads(stream.readline(65536))
                if msg.get("class") == "SKY":
                    stars = []
                    for sat in msg.get("satellites", [])[:256]:
                        el, az = sat.get("el"), sat.get("az")
                        if (
                            isinstance(el, (float, int))
                            and isinstance(az, (float, int))
                            and 0 <= el <= 90
                            and 0 <= az <= 360
                        ):
                            stars.append(
                                (int(sat["PRN"]), el, az, bool(sat.get("used")))
                            )
                    return str(msg.get("device", "gpsd")), stars
    raise ValueError("No satellite positions received from gpsd.")


def draw_sky(area, stars):
    def draw(widget, ctx):
        w, h = widget.get_allocated_width(), widget.get_allocated_height()
        ctx.translate(w / 2, h / 2)
        r = max(1, min(w, h) / 2 - 42)
        ctx.set_source_rgb(0.05, 0.09, 0.14)
        ctx.arc(0, 0, r, 0, math.tau)
        ctx.fill()
        ctx.set_source_rgb(0.26, 0.43, 0.53)
        for i in range(1, 4):
            ctx.arc(0, 0, r * i / 3, 0, math.tau)
            ctx.stroke()
        ctx.set_font_size(15)
        for i, title in enumerate("NESW"):
            x, y = math.sin(i * math.pi / 2), -math.cos(i * math.pi / 2)
            ctx.move_to(0, 0)
            ctx.line_to(r * x, r * y)
            ctx.stroke()
            ctx.move_to((r + 21) * x - 5, (r + 21) * y + 5)
            ctx.show_text(title)
        ctx.set_font_size(11)
        for prn, el, az, used in stars:
            distance = (90 - el) * r / 90
            x, y = (
                distance * math.sin(math.radians(az)),
                -distance * math.cos(math.radians(az)),
            )
            ctx.set_source_rgb(*((0.28, 0.95, 0.72) if used else (0.67, 0.74, 0.86)))
            ctx.arc(x, y, 14, 0, math.tau)
            ctx.fill()
            ctx.set_source_rgb(0.04, 0.09, 0.14)
            ctx.move_to(x - ctx.text_extents(str(prn)).width / 2, y + 4)
            ctx.show_text(str(prn))

    area.connect("draw", draw)


def sky():
    panel = page()
    area = Gtk.DrawingArea()
    label = Gtk.Label(label="Waiting for local gpsd", xalign=0)
    panel.add(label)
    panel.pack_start(area, True, True, 0)
    stars = []

    draw_sky(area, stars)

    def display(value, error):
        stars.clear()
        if error:
            label.set_text("gpsd unavailable at localhost:2947   •   " + error)
        else:
            device, observations = value
            stars.extend(observations)
            label.set_text(
                f"{device}   •   {len(stars)} visible   •   {sum(s[-1] for s in stars)} used in fix (green)"
            )
        area.queue_draw()

    monitor(panel, 3, gps_sky, display)
    return panel


def oscillator():
    panel = page()
    models = Gtk.ComboBoxText()
    models.append("Sa53", "SA.53")
    models.append("Mro50", "mRO-50")
    models.set_active(0)
    label = Gtk.Label(xalign=0)
    label.set_line_wrap(True)
    image = Gtk.Image()

    def render(*_):
        path = ROOT / "Models" / (models.get_active_id() + "Loop.png")
        image.set_from_pixbuf(
            GdkPixbuf.Pixbuf.new_from_file_at_scale(str(path), 940, 465, True)
        )

    models.connect("changed", render)
    render()
    panel.add(
        row(
            Gtk.Label(label="Reference diagram"),
            models,
            Gtk.Label(label="Live status from local oscillatord on port 2958"),
        )
    )
    panel.add(image)
    panel.add(label)

    def request():
        with socket.create_connection(("127.0.0.1", 2958), 2) as sock:
            sock.sendall(b'{"request":0}')
            data = bytearray()
            while len(data) < 65536:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                data.extend(chunk)
                try:
                    result = json.loads(data.rstrip(b"\x00\n"))
                except json.JSONDecodeError:
                    continue
                if (
                    result.get("service") == "oscillatord"
                    and result.get("protocol_version") == 1
                ):
                    return result
                break
            raise ValueError("Invalid oscillatord v1 response.")

    def display(value, error):
        if error:
            label.set_text("No live oscillator data   •   " + error)
        else:
            label.set_text(
                "\n".join(
                    name.title()
                    + "   "
                    + "     ".join(
                        f"{k}  {v}" for k, v in (value.get(name) or {}).items()
                    )[:220]
                    for name in ("clock", "oscillator", "gnss", "disciplining")
                )
            )

    monitor(panel, 2, request, display)
    return panel


def board(replay=None):
    panel = page()
    label = Gtk.Label(
        label="Manual view   •   Rotate with the sliders or select an IIO accelerometer"
    )
    area = Gtk.DrawingArea()
    area.set_size_request(660, 380)
    tilt = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, -180, 180, 1)
    turn = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, -180, 180, 1)
    for control, initial in [(tilt, -14), (turn, 21)]:
        control.set_size_request(210, 42)
        control.set_value(initial)
        control.connect("value-changed", lambda *_: area.queue_draw())
    source = Gtk.ComboBoxText()
    source.append("manual", "Manual")
    source.append("demo", "Simulated WiWi")
    if replay is not None:
        source.append("recording", "Captured orientation")
    orientation = {}

    def center(*_):
        orientation.clear()
        area.queue_draw()

    source.connect("changed", center)
    for path in sorted(Path("/sys/bus/iio/devices").glob("iio:device*")):
        if (path / "in_rot_quaternion_raw").exists():
            source.append("fused:" + str(path), path.name + " WiWi WXYZ")
        if all((path / ("in_accel_" + a + "_raw")).exists() for a in "xyz"):
            source.append(str(path), path.name)
    source.set_active(2 if replay is not None else 0)
    panel.add(
        row(
            source,
            Gtk.Label(label="Pitch"),
            tilt,
            Gtk.Label(label="Yaw"),
            turn,
            button("Recenter", center),
        )
    )
    panel.pack_start(area, True, True, 0)
    panel.add(label)
    triangles = []
    models = ROOT / "Models"
    if not models.is_dir():
        models = Path(__file__).resolve().parents[3] / "Models"
    with (models / "TimeCard.mesh").open("rb") as stream:
        magic, n = struct.unpack("<4sI", stream.read(8))
        if magic != b"TCM1":
            raise ValueError("Unsupported Time Card mesh")
        for _ in range(n):
            mat, count = struct.unpack("<II", stream.read(8))
            for _ in range(count // 3):
                triangles.append(
                    (mat, [struct.unpack("<8f", stream.read(32)) for _ in range(3)])
                )
    textures = []
    for face in ("Front", "Back"):
        pixbuf = GdkPixbuf.Pixbuf.new_from_file(
            str(models / ("TimeCard" + face + ".jpg"))
        )
        textures.append(Gdk.cairo_surface_create_from_pixbuf(pixbuf, 1, None))

    def draw(widget, ctx):
        w, h = widget.get_allocated_width(), widget.get_allocated_height()
        a, b = map(math.radians, [tilt.get_value(), turn.get_value()])
        sa, ca, sb, cb = math.sin(a), math.cos(a), math.sin(b), math.cos(b)
        scale = min(w / 2.32, h / 1.45)

        def rotate(x, y, z):
            if "rotation" in orientation:
                x, y, z = pose.transform(orientation["rotation"], (x, y, z))
                return w / 2 + scale * x, h / 2 - scale * y, z
            q = ca * z + sa * y
            return (
                w / 2 + scale * (cb * x + sb * q),
                h / 2 - scale * (ca * y - sa * z),
                cb * q - sb * x,
            )

        visible = []
        for mat, points in triangles:
            nz = rotate(*points[0][3:6])[2]
            if nz <= 0:
                continue
            proj = [rotate(*p[:3]) for p in points]
            visible.append((sum(p[2] for p in proj), mat, points, proj, nz))
        for _, mat, points, proj, nz in sorted(visible, key=lambda item: item[0]):
            ctx.new_path()
            for x, y, _ in proj:
                ctx.line_to(x, y)
            ctx.close_path()
            if mat in (0, 1):
                surface = textures[mat]

                def matrix(rows):
                    (x, y), (x1, y1), (x2, y2) = rows
                    return cairo.Matrix(x1 - x, y1 - y, x2 - x, y2 - y, x, y)

                mapped = matrix([(p[0], p[1]) for p in proj])
                if abs(mapped.xx * mapped.yy - mapped.xy * mapped.yx) < 0.001:
                    continue
                mapped.invert()
                uv = matrix(
                    [
                        (p[6] * surface.get_width(), p[7] * surface.get_height())
                        for p in points
                    ]
                )
                pattern = cairo.SurfacePattern(surface)
                pattern.set_matrix(mapped.multiply(uv))
                ctx.set_source(pattern)
            else:
                ctx.set_source_rgb(
                    *[((mat >> i) & 255) / 255 * (0.58 + 0.42 * nz) for i in (16, 8, 0)]
                )
            ctx.fill()

    area.connect("draw", draw)

    def update():
        active = source.get_active_id()
        if not panel.get_mapped():
            return True
        if active == "manual":
            label.set_text("Manual view   •   Time Card sensor frame")
            return True
        try:
            if active in ("demo", "recording") or active.startswith("fused:"):
                if active == "recording":
                    if not replay.get("frames"):
                        label.set_text("Capture orientation to start playback.")
                        orientation.clear()
                        area.queue_draw()
                        return True
                    frames = replay["frames"]
                    idx = int(
                        (
                            (time.monotonic() - replay["started"])
                            % (frames[-1]["seconds"] + 0.05)
                        )
                        * 1000
                    )
                    frame = next(
                        (r for r in reversed(frames) if r["seconds"] * 1000 <= idx),
                        frames[0],
                    )
                    q = frame["quaternion"]
                    title = f"{replay['source']} replay   •   {frame['seconds']:.2f} s   •   accuracy {frame['accuracy']}"
                elif active == "demo":
                    t = time.monotonic()
                    q = pose.product(
                        pose.axis(2, 25 * math.sin(t / 3)),
                        pose.axis(0, 30 * math.sin(t)),
                    )
                    title = "Simulation"
                else:
                    q = pose.quaternion(Path(active[6:]))
                    title = "WiWi   •   Fused WXYZ"
                frame = pose.board(q)
                if "camera" not in orientation:
                    orientation["camera"] = pose.camera(frame)
                orientation["rotation"] = pose.product(orientation["camera"], frame)
                label.set_text(title + "   •   " + "   ".join(f"{x:+.3f}" for x in q))
                area.queue_draw()
                return True
            x, y, z = [
                float((Path(active) / f"in_accel_{a}_raw").read_text()) for a in "xyz"
            ]
            if not 0 < math.hypot(x, y, z) < 1e9:
                raise ValueError("No valid gravity vector")
            tilt.set_value(math.degrees(math.atan2(y, z)))
            turn.set_value(math.degrees(math.atan2(-x, math.hypot(y, z))))
            label.set_text(
                f"{active}   •   Raw gravity vector  {x:g}   {y:g}   {z:g}   •   Tilt only, no absolute heading"
            )
        except (OSError, ValueError) as exc:
            label.set_text(str(exc))
        return True

    timer = GLib.timeout_add(90, update)
    panel.connect("destroy", lambda *_: GLib.source_remove(timer))
    return panel


def hardware(window, options):
    window.set_default_size(1100, 740)
    tabs = Gtk.Notebook()
    for name, create in [
        ("3D card & IMU", board),
        ("Satellite sky", sky),
        ("Atomic clock", oscillator),
    ]:
        tabs.append_page(create(), Gtk.Label(label=name))
    tabs.append_page(routing(window, options), Gtk.Label(label="Card controls"))
    if options.ssh:
        tabs.set_current_page(3)
    window.add(tabs)


def routing(window, options):
    panel = page()
    host = options.ssh or "Local system"
    heading = Gtk.Label(
        label=f"{host}   •   Inspect the selected card before requesting a change.",
        xalign=0,
    )
    heading.set_line_wrap(True)
    panel.add(heading)
    inventory = Gtk.ComboBoxText()
    sources = Gtk.ComboBoxText()
    counters = Gtk.ComboBoxText()
    seconds = Gtk.SpinButton.new_with_range(0, 255, 1)
    seconds.set_value(1)
    sma = Gtk.ComboBoxText()
    direction = Gtk.ComboBoxText()
    for value in ("input", "output", "disabled"):
        direction.append_text(value)
    function = Gtk.SpinButton.new_with_range(0, 65535, 1)
    details = Gtk.TextView(
        editable=False, monospace=True, wrap_mode=Gtk.WrapMode.WORD_CHAR
    )
    detailbox = Gtk.ScrolledWindow()
    detailbox.add(details)
    connection = None

    def close(*_):
        nonlocal connection
        if connection:
            connection.close()
            connection = None

    window.connect("destroy", close)

    def request(op, **args):
        nonlocal connection
        if not connection:
            if options.ssh:
                connection = Bridge(options.ssh, options.bridge)
            else:
                import linux_bridge

                class Local:
                    session = linux_bridge.Session(
                        linux_bridge.LinuxHardware(), control=True
                    )

                    def call(self, op, **params):
                        return self.session.handle(dict(op=op, **params))

                    def close(self):
                        self.call("cancel")

                connection = Local()
        return connection.call(op, **args)

    def inspect():
        for control in controls.values():
            control.set_sensitive(False)
        for combo in (sources, counters, sma):
            combo.remove_all()
        details.get_buffer().set_text("")
        service = inventory.get_active_id()
        if not service:
            return
        try:
            data = request("snapshot", service=service)
            if data.get("service") != service or not data.get("connected"):
                raise ValueError("The selected card is no longer available.")
            for item in data.get("clock", {}).get("sources", []):
                sources.append(str(item["id"]), item["name"])
            for item in data.get("frequency", []):
                counters.append(str(item["counter"]), "Counter " + str(item["counter"]))
            for item in data.get("sma", []):
                if item.get("present") and not item.get("fixed_direction"):
                    sma.append(str(item["connector"]), "SMA " + str(item["connector"]))
            for action in data.get("actions", []):
                if action in controls:
                    controls[action].set_sensitive(True)
            details.get_buffer().set_text(json.dumps(data, indent=2))
            heading.set_text(f"{host}   •   {data.get('board')}   •   {service}")
        except (
            OSError,
            ValueError,
            LookupError,
            TypeError,
            RuntimeError,
            ArithmeticError,
            AttributeError,
        ) as exc:
            heading.set_text(str(exc))
            close()

    def refresh():
        inventory.remove_all()
        try:
            data = request("snapshot")
            for card in data["cards"]:
                inventory.append(
                    card["id"],
                    f"{card['name']}   {card.get('serial') or ''}   {card['id']}",
                )
            heading.set_text(
                host
                + "   •   "
                + ("Select a card" if data["cards"] else "No accessible Time Card")
            )
        except (
            OSError,
            ValueError,
            LookupError,
            TypeError,
            RuntimeError,
            ArithmeticError,
            AttributeError,
        ) as exc:
            heading.set_text(str(exc))
            close()

    def change(action, args):
        service = inventory.get_active_id()
        if not service or not all(args):
            message(window, "Select all settings first.")
            return
        try:
            review = request("prepare", service=service, action=action, args=args)[
                "review"
            ]
            if review.get("service") != service or not review.get("token"):
                raise ValueError("Invalid review. No changes applied.")
            if message(
                window,
                f"{host}   •   {service}\n{review['summary']}\n{review['detail']}",
                True,
            ):
                request("apply", service=service, token=review["token"])
                inspect()
            else:
                request("cancel")
        except (
            OSError,
            ValueError,
            LookupError,
            TypeError,
            RuntimeError,
            ArithmeticError,
            AttributeError,
        ) as exc:
            close()
            message(window, str(exc) + "\nCheck the device state before retrying.")

    controls = {
        "source": row(
            sources,
            button(
                "Review clock source",
                lambda: change("source", [sources.get_active_id()]),
            ),
        ),
        "frequency": row(
            counters,
            seconds,
            Gtk.Label(label="seconds (0 disables)"),
            button(
                "Review counter",
                lambda: change(
                    "frequency",
                    [counters.get_active_id(), str(seconds.get_value_as_int())],
                ),
            ),
        ),
        "sma": row(
            sma,
            direction,
            Gtk.Label(label="Function ID"),
            function,
            button(
                "Review SMA routing",
                lambda: change(
                    "sma",
                    [
                        sma.get_active_id(),
                        direction.get_active_text(),
                        str(function.get_value_as_int()),
                    ],
                ),
            ),
        ),
    }
    panel.add(
        row(button("Discover cards", refresh), inventory, button("Read back", inspect))
    )
    for group in controls.values():
        group.set_sensitive(False)
        panel.add(group)
    inventory.connect("changed", lambda *_: inspect())
    panel.pack_start(detailbox, True, True, 0)
    return panel
