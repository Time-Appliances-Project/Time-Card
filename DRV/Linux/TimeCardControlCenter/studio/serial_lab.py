# SPDX-License-Identifier: MIT
"""Opt-in Linux serial sessions. Preserve original port settings on close."""

import collections
import csv
import fcntl
import json
import os
import stat
import termios
import time
import tty
from pathlib import Path

from atomic_serial import IDENTITY, LIMITS, PARAMETERS
from gi.repository import GLib, Gtk
from hardware import draw_sky, row
from main import button, choose, message
from receiver import RATES, Decoder, read_rate, sample, ubx, write_rate
from serial_options import configuration, selection

LIMIT = 4 * 1024 * 1024


def serial_lab(panel, window, options, satellites=None):
    if options.ssh:
        panel.add(
            Gtk.Label(
                label="Serial ports and capture files are local to this computer.",
                xalign=0,
            )
        )
    ports = Gtk.ComboBoxText()
    rate = Gtk.ComboBoxText()
    for baud in (4800, 9600, 19200, 38400, 57600, 115200, 230400, 460800, 921600):
        rate.append_text(str(baud))
    rate.set_active(5)
    output = Gtk.TextView(editable=False, monospace=True, wrap_mode=Gtk.WrapMode.CHAR)
    search = Gtk.SearchEntry()
    pause = Gtk.CheckButton(label="Pause view")
    status = Gtk.Label(xalign=0)
    view = Gtk.ComboBoxText()
    for mode in ("Decoded", "Hex", "ASCII", "Decimal", "Binary"):
        view.append_text(mode)
    view.set_active(0)
    sky = Gtk.DrawingArea()
    stars = []
    draw_sky(sky, stars)
    sky.set_size_request(350, 300)
    summary = Gtk.Label(xalign=0)
    summary.set_line_wrap(True)
    setting = Gtk.ComboBoxText()
    for key in RATES:
        setting.append_text(key)
    setting.set_active(0)
    target = Gtk.Entry(width_chars=7, placeholder_text="Value")
    current = Gtk.Label(xalign=0)
    commands = Gtk.ComboBoxText()
    requests = {
        "RF and antenna": ubx(10, 0x38, b""),
        "u-blox identity": ubx(10, 4, b""),
        "u-blox fix": ubx(1, 7, b""),
        "u-blox satellites": ubx(1, 0x35, b""),
        "u-blox GPS time": ubx(1, 0x20, b""),
        "u-blox UTC": ubx(1, 0x21, b""),
        "u-blox leap seconds": ubx(1, 0x26, b""),
        "Survey status": ubx(1, 0x3B, b""),
    }
    for name in [*IDENTITY, *PARAMETERS, "sync", "store", "load", "ackalm"]:
        requests["SA.53 " + name] = None
    for cmd in requests:
        commands.append_text(cmd)
    commands.set_active(0)
    framing = selection(["8N1", "8N2", "8E1", "8O1", "7E1", "7O1", "7E2", "7O2"])
    flow = selection(["No flow", "RTS/CTS", "XON/XOFF"])
    state = {
        "fd": None,
        "decoder": Decoder(),
        "bytes": bytearray(),
        "lines": collections.deque(maxlen=4096),
        "rx": 0,
        "tx": 0,
    }

    def show_rate(*_):
        reading = state["decoder"].rate
        if reading and reading[0] == setting.get_active_text():
            current.set_text(f"RAM {reading[1]}")
        else:
            current.set_text("Read first")

    def reset():
        state["pending"] = None
        state["decoder"] = Decoder()
        state["bytes"].clear()
        state["lines"].clear()
        state["rx"] = state["tx"] = 0

    def scan():
        ports.remove_all()
        if not options.demo:
            for pattern in ("ttyUSB*", "ttyACM*", "ttyS*", "ttyOCP*"):
                for path in sorted(Path("/dev").glob(pattern)):
                    if path.is_char_device():
                        ports.append_text(str(path))

    def render(*_):
        status.set_text(
            f"{state.get('source', 'Replay or select a free serial port')}   •   RX {state['rx']:,}   TX {state['tx']:,}   Rejected {state['decoder'].bad}   •   Retains latest 4 MiB"
        )
        show_rate()
        if pause.get_active():
            return
        stars[:] = state["decoder"].stars
        summary.set_text(
            (
                state["decoder"].summary
                + f"   •   {sum(x[-1] for x in stars)} used (green)"
            )
            if stars
            else "Waiting for UBX NAV-SAT"
        )
        sky.queue_draw()
        mode = view.get_active_text()
        if mode == "Decoded":
            lines = list(state["lines"])
        else:
            data = state["bytes"][-4096:]
            if mode == "ASCII":
                lines = (
                    data.decode("ascii", "replace").replace("\x00", " ").splitlines()
                )
            else:
                fmt = {"Hex": "02X", "Binary": "08b", "Decimal": "03d"}[mode]
                lines = [
                    " ".join(format(b, fmt) for b in data[i : i + 16])
                    for i in range(0, len(data), 16)
                ]
        needle = search.get_text().lower()
        output.get_buffer().set_text(
            "\n".join([line for line in lines if needle in line.lower()][-300:])
        )

    def feed(data):
        state["rx"] += len(data)
        state["bytes"].extend(data)
        del state["bytes"][:-LIMIT]
        messages = state["decoder"].feed(data)
        state["lines"].extend(messages)
        if satellites is not None and any(
            line.startswith("NAV-SAT") for line in messages
        ):
            stars = state["decoder"].stars
            if state["fd"] is not None or options.demo:
                satellites.update(
                    at=time.monotonic(),
                    visible=len(stars),
                    used=sum(int(star[-1]) for star in stars),
                )
        reading = state["decoder"].rate
        pending = state.get("pending")
        if pending and reading and pending[0] == reading[0]:
            state["pending"] = None
            state["lines"].append(
                "RAM readback verified"
                if reading[1] == pending[1]
                else "RAM readback differs. Check receiver."
            )

    def close(*_):
        fd = state["fd"]
        if fd is None:
            return
        state["fd"] = None
        if satellites is not None:
            satellites.clear()
        state["pending"] = None
        state["decoder"].rate = None
        try:
            if state.get("watch"):
                GLib.source_remove(state["watch"])
            termios.tcsetattr(fd, termios.TCSANOW, state["old"])
        except (OSError, termios.error) as exc:
            message(window, "Check serial settings on the host. " + str(exc))
        finally:
            os.close(fd)
            state["source"] = "Disconnected"
            render()

    def receive(fd, events):
        if events & (GLib.IO_ERR | GLib.IO_HUP):
            state["watch"] = None
            close()
            return False
        try:
            data = os.read(fd, 32768)
            if data:
                feed(data)
                render()
        except BlockingIOError:
            pass
        except OSError:
            state["watch"] = None
            close()
            return False
        return True

    def connect():
        path = ports.get_active_text()
        if not path or state["fd"] is not None:
            return message(
                window, "Choose an available port and close any previous session first."
            )
        if not message(
            window,
            f"Open {path} at {rate.get_active_text()} baud, {framing.get_active_text()}, {flow.get_active_text()}? Close other readers first. Opening may change modem lines.",
            True,
        ):
            return
        fd = None
        try:
            fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK | os.O_NOFOLLOW)
            if not stat.S_ISCHR(os.fstat(fd).st_mode):
                raise ValueError("Invalid port.")
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            old = termios.tcgetattr(fd)
            state.update(fd=fd, old=old, watch=None, source=path)
            tty.setraw(fd, termios.TCSANOW)
            attrs = termios.tcgetattr(fd)
            bits, parity, stop = framing.get_active_text()
            attrs[2] &= ~(
                termios.CSTOPB
                | termios.CRTSCTS
                | termios.PARENB
                | termios.PARODD
                | termios.CSIZE
            )
            attrs[0] &= ~(termios.IXON | termios.IXOFF | termios.IXANY)
            attrs[2] |= termios.CS8 if bits == "8" else termios.CS7
            if stop == "2":
                attrs[2] |= termios.CSTOPB
            if parity != "N":
                attrs[2] |= termios.PARENB
            if parity == "O":
                attrs[2] |= termios.PARODD
            if flow.get_active() == 1:
                attrs[2] |= termios.CRTSCTS
            if flow.get_active() == 2:
                attrs[0] |= termios.IXON | termios.IXOFF
            attrs[4] = attrs[5] = getattr(termios, "B" + rate.get_active_text())
            termios.tcsetattr(fd, termios.TCSANOW, attrs)
            reset()
            state["watch"] = GLib.io_add_watch(
                fd,
                GLib.PRIORITY_DEFAULT,
                GLib.IO_IN | GLib.IO_ERR | GLib.IO_HUP,
                receive,
            )
            render()
        except (OSError, ValueError, termios.error) as exc:
            if state["fd"] is not None:
                close()
            elif fd is not None:
                os.close(fd)
            message(window, str(exc))

    def transmit(data):
        sent = os.write(state["fd"], data)
        state["tx"] += sent
        if sent != len(data):
            raise OSError("Incomplete serial transmission.")
        render()

    def request(cmd, packet):
        fd = state["fd"]
        if fd is None:
            return message(window, "Open a local receiver port first.")
        if (
            message(window, f"Send {cmd} request on {state['source']}?", True)
            and state["fd"] == fd
        ):
            try:
                transmit(packet)
            except OSError as exc:
                message(window, str(exc))

    def send():
        cmd = commands.get_active_text()
        packet = requests[cmd]
        if packet is None:
            if state["fd"] is None:
                return message(window, "Open the local SA.53 port first.")
            if (
                message(window, f"Query {cmd} on {state['source']}?", True)
                and state["fd"] is not None
            ):
                try:
                    key = cmd[6:]
                    if key in ("sync", "store", "load", "ackalm"):
                        return message(
                            window, "Choose Review clock change to issue this command."
                        )
                    transmit(state["decoder"].clock.read(key))
                except (ValueError, OSError) as exc:
                    message(window, str(exc))
            return
        request(cmd, packet)

    atomic_value = Gtk.Entry(width_chars=12, placeholder_text="Integer")

    def tune():
        key = commands.get_active_text().removeprefix("SA.53 ")
        if key in ("sync", "store", "load", "ackalm") and state["fd"] is not None:
            try:
                mask = int(atomic_value.get_text(), 0) if key == "ackalm" else 0
                clock = state["decoder"].clock
                action = {
                    "sync": "Jam synchronize now. PPS can step.",
                    "store": "Store settings in nonvolatile memory.",
                    "load": "Replace live settings from nonvolatile memory.",
                    "ackalm": f"Acknowledge alarm mask {mask:#x}.",
                }[key]
                if (
                    message(
                        window,
                        f"{state['source']}   •   {action}\nIssue this command once? Inspect the SA.53 response and query device? again.",
                        True,
                    )
                    and state["fd"] is not None
                    and state["decoder"].clock is clock
                ):
                    transmit(clock.command(key, mask))
            except (ValueError, OSError) as exc:
                message(window, str(exc))
            return
        if key not in LIMITS or state["fd"] is None:
            return message(
                window,
                "Open the SA.53 port, query device?, then query a writable parameter in the command menu.",
            )
        clock = state["decoder"].clock
        try:
            value = int(atomic_value.get_text())
            before = clock.review(key, value)
            if not message(
                window,
                f"{state['source']}   •   {before[0][0]}\n{key}   {before[1][0]} → {value}\nThis can step PPS or alter clock discipline. Apply once and request readback?",
                True,
            ):
                return
            if state["fd"] is None or clock is not state["decoder"].clock:
                raise ValueError("Session changed.")
            transmit(clock.apply(key, value, before))
            state["lines"].append(
                f"Requested {key}. Check tagged readback before continuing."
            )
            render()
        except (ValueError, OSError) as exc:
            message(window, str(exc))

    def poll():
        name = setting.get_active_text()
        state["decoder"].rate = None
        show_rate()
        request("Read " + name, read_rate(name))

    def change():
        fd = state["fd"]
        if fd is None:
            return message(window, "Receiver configuration needs an open local port.")
        name = setting.get_active_text()
        decoder = state["decoder"]
        try:
            value = int(target.get_text())
            reading = decoder.rate
            write_rate(name, value, reading)
            if not message(
                window,
                f"Change {name} from {reading[1]} to {value} in RAM on {state['source']}? This can interrupt GNSS timing and serial data. UART rates count navigation cycles. Zero disables the message.",
                True,
            ):
                return
            if (
                fd != state["fd"]
                or decoder is not state["decoder"]
                or reading != decoder.rate
            ):
                raise ValueError("Receiver changed. Read again.")
            packet = write_rate(name, value, reading)
            decoder.rate = None
            pending = (name, value)
            state["pending"] = pending

            def timeout():
                if state.get("pending") is pending:
                    state["pending"] = None
                    state["lines"].append(
                        "RAM change unconfirmed. Read receiver settings again."
                    )
                    render()
                return False

            GLib.timeout_add(3000, timeout)
            transmit(packet + read_rate(name))
        except (OSError, ValueError) as exc:
            message(window, str(exc))

    def example():
        reset()
        state["source"] = "Simulation"
        feed(sample())
        render()

    def replay():
        if state["fd"] is not None:
            return message(window, "Disconnect the serial port before replay.")
        path = choose(window, title="Replay binary, NMEA or UBX")
        if not path:
            return
        try:
            with open(path, "rb") as f:
                data = f.read(LIMIT + 1)
            if len(data) > LIMIT:
                raise ValueError("Replay up to 4 MiB at a time.")
            reset()
            state["source"] = Path(path).name
            for offset in range(0, len(data), 4096):
                feed(data[offset : offset + 4096])
            render()
        except (OSError, ValueError) as exc:
            message(window, str(exc))

    def export(suffix):
        path = choose(window, True, "capture." + suffix)
        if not path:
            return
        try:
            if suffix == "bin":
                Path(path).write_bytes(state["bytes"])
            elif suffix == "csv":
                with open(path, "w", newline="") as f:
                    writer = csv.writer(f)
                    writer.writerow(["record", "message"])
                    for i, line in enumerate(state["lines"]):
                        writer.writerow(
                            [
                                i,
                                "'" + line
                                if line.lstrip().startswith(("=", "+", "-", "@"))
                                else line,
                            ]
                        )
            else:
                Path(path).write_text(json.dumps(list(state["lines"]), indent=2))
        except OSError as exc:
            message(window, str(exc))

    view.connect("changed", render)
    pause.connect("toggled", render)
    search.connect("search-changed", render)
    window.connect("destroy", close)
    panel.add(
        row(
            ports,
            rate,
            framing,
            flow,
            button("Scan", scan),
            button("Open", connect),
            button("Close", close),
            commands,
            button("Query", send),
        )
    )
    panel.add(
        row(
            button("Replay", replay),
            view,
            search,
            pause,
            *[
                button(s.upper(), lambda ext=s: export(ext))
                for s in ("bin", "csv", "json")
            ],
        )
    )
    setting.connect("changed", show_rate)
    panel.add(
        row(
            Gtk.Label(label="u-blox"),
            setting,
            button("Read RAM", poll),
            current,
            target,
            button("Review change", change),
            button(
                "Receiver setup", lambda: configuration(window, state, transmit, render)
            ),
        )
    )
    panel.add(
        row(
            Gtk.Label(label="SA.53   •   Select parameter above"),
            atomic_value,
            button("Review clock change", tune),
            Gtk.Label(label="Read device? and parameter before editing"),
        )
    )
    panel.add(status)
    scroll = Gtk.ScrolledWindow()
    scroll.add(output)
    split = Gtk.Paned(orientation=Gtk.Orientation.HORIZONTAL)
    split.pack1(scroll, True, False)
    side = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
    side.pack_start(sky, True, True, 0)
    side.add(summary)
    split.pack2(side, False, False)
    split.set_position(610)
    panel.pack_start(split, True, True, 0)
    if options.demo:
        example()
    scan()
    render()
