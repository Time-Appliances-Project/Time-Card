// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Collections.Generic;
using System.Diagnostics;

namespace TimeCardControlCenter
{
    // Per connection, never shared across devices. The WiWi FPGA can expose
    // the receiver UART without exposing the optional GNSS summary registers.
    internal sealed class GnssLed
    {
        internal enum State { Unknown, NoFix, Searching, Locked }
        internal const int LifetimeMs = 5000;
        private readonly List<byte> buffer = new List<byte>();
        private readonly Stopwatch clock = Stopwatch.StartNew();
        private bool drained;
        private uint? lastEpoch;
        private long lastUpdate = -1;
        private State receiver;
        internal int Satellites { get; private set; }
        internal uint? Epoch { get { return lastEpoch; } }

        private static readonly uint[] WiWiChannels = { 4u, 5u, 2u, 3u, 0u, 1u };

        internal static uint WiWiPhysicalIndex(uint logical)
        {
            return logical < WiWiChannels.Length ? WiWiChannels[logical] : logical;
        }

        internal static bool IsIdleBlueFlag(uint led, uint blue, uint openMask, uint shortMask)
        {
            return led == 0 && blue == 0 && (openMask & 0x7000u) == 0 &&
                (shortMask & 0x7000u) == 0x4000u;
        }

        internal static State Choose(bool available, bool valid, bool satellitesValid,
            int seen, State fallback)
        {
            if (!available) return fallback;
            if (valid) return State.Locked;
            return satellitesValid && seen > 0 ? State.Searching : State.NoFix;
        }

        internal static byte[] Color(State state)
        {
            switch (state)
            {
                case State.Locked: return new byte[]{0, 180, 30};
                case State.Searching: return new byte[]{170, 78, 0};
                case State.NoFix: return new byte[]{180, 0, 0};
                default: return new byte[]{145, 64, 0};
            }
        }

        internal State Current(long now)
        {
            return lastUpdate >= 0 && now >= lastUpdate && now - lastUpdate < LifetimeMs
                ? receiver : State.Unknown;
        }

        internal State Latest { get { return Current(clock.ElapsedMilliseconds); } }

        // Feed only complete, checksum-validated messages from port 0. Do not
        // extend the lifetime of a fix by replaying a cached navigation epoch.
        internal void Feed(byte[] bytes, long now)
        {
            buffer.AddRange(bytes);
            byte cls, id;
            byte[] p;
            while (TimeCardClient.TryTakeUbxFrame(buffer, out cls, out id, out p))
            {
                if (cls != 1 || id != 7 || p.Length != 92) continue;
                uint epoch = BitConverter.ToUInt32(p, 0);
                if (epoch >= 604800000u || epoch == lastEpoch) continue;
                if (lastEpoch.HasValue && Current(now) != State.Unknown &&
                    (epoch + 604800000u - lastEpoch.Value) % 604800000u > 302400000u)
                    continue;
                lastEpoch = epoch;
                lastUpdate = now;
                Satellites = p[23];
                // Time-only mode on a timing receiver can have gnssFixOK set.
                bool ok = (p[21] & 1) != 0 && p[20] >= 2 && p[20] <= 5;
                receiver = ok ? State.Locked : Satellites > 0 ? State.Searching : State.NoFix;
            }
        }

        internal void Pause()
        {
            drained = false;
            buffer.Clear();
        }

        // Drop queued data at start and after a gap. Read only what is already
        // available, without transmitting, changing baud or holding the bus
        // while waiting for the next one-second navigation cycle.
        internal void Poll(TimeCardClient card)
        {
            if (card.GetDisciplineLease().IsActive) { Pause(); return; }
            long start = clock.ElapsedMilliseconds;
            if (lastUpdate >= 0 && start - lastUpdate >= LifetimeMs)
            {
                Pause();
                lastUpdate = -1;
            }
            for (int i = 0; i < 40 && clock.ElapsedMilliseconds - start < 350; ++i)
            {
                var part = card.ReadUart(0, 256, 0);
                if (drained && part.Data.Length > 0) Feed(part.Data, clock.ElapsedMilliseconds);
                if (part.Data.Length < 256) { drained = true; return; }
            }
            // A full queue may still contain old fixes. Drain to a known
            // boundary before trusting any new observations.
            Pause();
            lastUpdate = -1;
        }
    }
}
