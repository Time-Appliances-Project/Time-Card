# SPDX-License-Identifier: MIT
"""Native WebKit file and Time Stick services, scoped to the embedded session."""

import base64
import binascii
import json
import os
import re
import stat
from pathlib import Path


def ports(root=Path("/sys/class/sound")):
    devices = {}
    for path in root.glob("midiC*D*"):
        if not re.fullmatch(r"midiC\d+D\d+", path.name):
            continue
        for parent in path.resolve().parents:
            try:
                label = (parent / "product").read_text().strip()
            except OSError:
                continue
            if re.search(r"time[\s_-]*stick", label, re.IGNORECASE):
                for direction in ["in", "out"]:
                    devices[direction + "-" + path.name] = {
                        "id": direction + "-" + path.name,
                        "name": label,
                        "input": direction == "in",
                        "manufacturer": "ISPCS",
                    }
            break
    return devices


def midi_bytes(values):
    if (
        not isinstance(values, list)
        or not 0 < len(values) <= 65536
        or any(type(b) != int or not 0 <= b <= 255 for b in values)
    ):
        raise ValueError("Invalid Time Stick frame.")
    return bytes(values)


def install(window, manager, run, choose, message):
    import gi

    gi.require_version("JavaScriptCore", "4.1")
    from gi.repository import GLib
    from gi.repository import JavaScriptCore as JS

    handles = {}
    log = [None]

    def close_log():
        if log[0] is not None:
            stream, log[0] = log[0], None
            stream.close()

    def close(key):
        if key in handles:
            fd, watch = handles.pop(key)
            if watch:
                GLib.source_remove(watch)
            os.close(fd)

    def cleanup(*_):
        for key in list(handles):
            close(key)
        close_log()

    window.connect("destroy", cleanup)

    def request(item):
        if not isinstance(item, dict):
            raise TypeError("Invalid request")
        op = item["op"]
        if op == "midiList":
            return list(ports().values())
        if op == "midiOpen":
            key = item["id"]
            node = ports().get(key)
            if (
                not node
                or key in handles
                or not message(
                    window, "Connect to " + key + " on " + node["name"] + "?", True
                )
            ):
                raise ValueError("Time Stick unavailable or cancelled")
            name = key.split("-", 1)[1]
            fd = os.open(
                "/dev/snd/" + name,
                os.O_NOFOLLOW
                | os.O_NONBLOCK
                | (os.O_RDONLY if node["input"] else os.O_WRONLY),
            )
            try:
                st = os.fstat(fd)
                if (
                    not stat.S_ISCHR(st.st_mode)
                    or f"{os.major(st.st_rdev)}:{os.minor(st.st_rdev)}"
                    != (Path("/sys/class/sound") / name / "dev").read_text().strip()
                    or ports().get(key) != node
                ):
                    raise ValueError("MIDI device changed.")

                def receive(source, flags):
                    try:
                        data = os.read(source, 4096)
                        if data:
                            run(
                                "window.studioMidiReceive?.("
                                + json.dumps(key)
                                + ","
                                + json.dumps(list(data))
                                + ")"
                            )
                            return True
                    except BlockingIOError:
                        return True
                    except OSError:
                        pass
                    handles.pop(key, None)
                    os.close(source)
                    run("window.studioMidiLost?.(" + json.dumps(key) + ")")
                    return False

                watch = (
                    GLib.io_add_watch(
                        fd,
                        GLib.PRIORITY_DEFAULT,
                        GLib.IO_IN | GLib.IO_ERR | GLib.IO_HUP,
                        receive,
                    )
                    if node["input"]
                    else None
                )
                handles[key] = (fd, watch)
            except Exception:
                os.close(fd)
                raise
        elif op == "midiClose":
            close(item["id"])
        elif op == "midiSend":
            if not item["id"].startswith("out-"):
                raise ValueError("Select an output.")
            data = midi_bytes(item["bytes"])
            if os.write(handles[item["id"]][0], data) != len(data):
                raise OSError("Short MIDI transfer.")
        elif op in ("record", "save"):
            if op == "record" and log[0] is not None:
                raise ValueError("Close the current recording first.")
            name = Path(item["name"]).name
            if not name or len(name) > 200:
                raise ValueError("Invalid file name")
            path = choose(window, True, name)
            if not path:
                raise ValueError("Cancelled")
            if op == "record":
                log[0] = open(path, "w", encoding="utf8")  # noqa: SIM115 - open until recording stops
            else:
                data = base64.b64decode(item["bytes"], validate=True)
                Path(path).write_bytes(data)
        elif op == "append" and log[0] is not None:
            log[0].write(item["text"])
            log[0].flush()
        elif op == "close":
            close_log()
        else:
            raise ValueError("Unknown instrument request")
        return True

    def received(_, value, reply):
        try:
            raw = value.to_json(0)
            if not raw or len(raw) > 32 * 1024 * 1024:
                raise ValueError("Oversized instrument message")
            result = request(json.loads(raw))
            reply.return_value(
                JS.Value.new_from_json(value.get_context(), json.dumps(result))
            )
        except (
            OSError,
            TypeError,
            ValueError,
            LookupError,
            AttributeError,
            binascii.Error,
        ) as exc:
            reply.return_error_message(str(exc))
        return True

    manager.connect("script-message-with-reply-received::instrument", received)
    if not manager.register_script_message_handler_with_reply("instrument", None):
        raise RuntimeError("Could not attach Linux instrument services.")
