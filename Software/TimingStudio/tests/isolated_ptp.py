"""Generate a short software-timestamped cross-namespace integration test."""

import shlex
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import engine

print(r"""
set -euo pipefail
test "$(readlink /proc/self/ns/net)" != "$(readlink /proc/1/ns/net)"
test "$(ip -o link show | cut -d: -f2 | tr -d " ")" = lo
caps=$(awk '/^CapEff:/{print $2}' /proc/self/status)
test $(( (16#$caps >> 25) & 1 )) = 0
work=$(mktemp -d /tmp/studio-ptp.XXXXXXXX)
cd "$work"
cleanup(){
 for pid in \x24{master:-} \x24{client:-} \x24{peer:-}; do kill "$pid" 2>/dev/null || true; done
 wait || true
 cat master.log client.log 2>/dev/null || true
 cd /
 rm -rf -- "$work"
}
trap cleanup EXIT
mkdir gm rx
unshare --net sleep 20 &
peer=$!
sleep .25
test "$(readlink /proc/self/ns/net)" != "$(readlink /proc/$peer/ns/net)"
ip link add studio0 type veth peer name studio1 netns "$peer"
ip link set studio0 up
nsenter -t "$peer" -n ip link set studio1 up
""".replace(r"\x24", "$"))
tools = {"ptp4l": str(Path(sys.argv[1]) / "ptp4l")}
inv = dict(
    interfaces=[dict(id="studio" + str(k)) for k in range(2)], clocks=[], tools=tools
)
for k, role in enumerate(["Grandmaster", "Follower"]):
    spec = engine.validate(
        dict(
            role=role,
            nic="studio" + str(k),
            transport="L2",
            timestamp="software",
            servo="Monitor",
            syncLog=-2,
            announceLog=-1,
            domain=64,
        ),
        inv,
    )
    args = engine.command(spec, tools, ["gm", "rx"][k])
    assert "--free_running" in args
    print(
        ('nsenter -t "$peer" -n ' if k else "")
        + shlex.join(args)
        + " >"
        + ["master", "client"][k]
        + ".log 2>&1 &"
    )
    print(["master", "client"][k] + "=$!")
print("""
sleep 8
kill -0 "$master" "$client"
grep -q 'selected best master clock' client.log
grep -Eq 'master offset|master sync offset|rms ' client.log
""")
