// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Diagnostics;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media;

namespace TimeCardControlCenter
{
    public partial class MainWindow
    {
        // The GNSS page owns the live map. Manual receiver configuration and
        // its snapshot are deliberately independent of the passive stream.
        private int skyGeneration;
        private bool skyVisible, skyPaused, skyReading;
        private uint skyPort;
        private GnssLed skyReader;
        private byte[] previousSky;
        private UbloxReceiverSnapshot skyFrame;
        private readonly Stopwatch skyAge = new Stopwatch();

        private void SetSkyVisible(bool visible)
        {
            if (skyVisible == visible) return;
            skyVisible = visible;
            ResetSky();
        }

        private void ResetSky()
        {
            ++skyGeneration;
            skyPaused = false;
            skyReader = null;
            skyFrame = null;
            previousSky = null;
            skyAge.Reset();
            if (SkyToggle == null) return;
            SkyToggle.Content = "Pause map";
            SkyToggle.IsEnabled = false;
            ClearSkyMetrics();
            RenderUbloxSkyMap(null);
            if (skyVisible)
                SkyState(productSettings != null && productSettings.DemoMode ?
                    "Live map unavailable in Demo" : "Waiting for receiver", false);
        }

        private void SkyState(string text, bool live)
        {
            SkyMode.Text = text;
            SkyMode.Foreground = (Brush)FindResource(live ? "AccentBrush" : "MutedBrush");
        }

        private async void SkyToggle_Click(object sender, RoutedEventArgs e)
        {
            if (!skyVisible) return;
            if (skyPaused)
            {
                ResetSky();
                await RefreshSkyAsync();
                return;
            }
            PauseSky("Paused");
        }

        private void PauseSky(string reason)
        {
            ++skyGeneration;
            skyReader = null;
            skyPaused = true;
            SkyToggle.Content = "Resume map";
            SkyToggle.IsEnabled = true;
            SkyState(reason, false);
        }

        private void ClearNavigationMetrics()
        {
            UbloxFixText.Text = "-";
            UbloxFixText.Foreground = (Brush)FindResource("MutedBrush");
            UbloxFixDetailText.Text = "Waiting for NAV-PVT";
            UbloxUtcText.Text = UbloxAccuracyText.Text = "-";
            UbloxTimeAccuracyText.Text = UbloxPositionText.Text = "Unavailable";
        }

        private void ClearSkyMetrics()
        {
            ClearNavigationMetrics();
            UbloxSatelliteText.Text = "-";
            UbloxConstellationText.Text = "Waiting for satellite data";
        }

        private void ClearSky(string reason)
        {
            if (skyFrame != null)
            {
                skyFrame = null;
                RenderUbloxSkyMap(null);
                ClearSkyMetrics();
            }
            SkyState(reason, false);
        }

        private async Task RefreshSkyAsync()
        {
            if (!skyVisible || skyPaused || skyReading || deviceSelectionClosed ||
                deviceSwitching || (productSettings != null && productSettings.DemoMode)) return;
            if (client == null || !HasHardwareAccess(BrokerAccess.Configure))
            {
                SkyToggle.IsEnabled = false;
                ClearSky(client == null ? "Connect a Time Card" : "UART access requires configuration permission");
                return;
            }
            SkyToggle.IsEnabled = true;
            if (!CanSampleGnssLed())
            {
                ClearSky("Waiting for the receiver port");
                skyAge.Reset();
                skyReader = null;
                return;
            }
            if (!gnssLedRead.IsCompleted || UbloxReceiverCombo.SelectedIndex < 0) return;
            if (skyReader == null)
            {
                skyPort = SelectedUbloxPort();
                // One reader handles both NAV-PVT and NAV-SAT on primary UART.
                skyReader = skyPort == 0 ? gnssLed : new GnssLed();
                previousSky = skyReader.Sky;
                skyReader.Pause();
            }
            if (!skyAge.IsRunning) skyAge.Restart();
            int visit = skyGeneration;
            int generation = deviceSessionGeneration;
            var card = client;
            var reader = skyReader;
            uint port = skyPort;
            skyReading = true;
            try
            {
                var pending = Task.Run(() => reader.Poll(card, port));
                gnssLedRead = pending;
                bool available = await pending;
                if (visit != skyGeneration || !IsDeviceSessionCurrent(card, generation) ||
                    !CanSampleGnssLed()) return;
                if (!available)
                {
                    ClearSky("Clock discipline is active");
                    PauseSky("Clock discipline is active");
                    return;
                }
                if (reader.Sky != null && reader.Sky != previousSky)
                {
                    previousSky = reader.Sky;
                    skyFrame = UbloxClient.SkySnapshot(reader.Sky, reader.Navigation);
                    skyAge.Restart();
                    ShowSatelliteMetrics(skyFrame);
                    if (reader.Navigation != null && reader.Epoch == reader.SkyEpoch)
                        ShowNavigationMetrics(skyFrame);
                    else
                        ClearNavigationMetrics();
                    RenderUbloxSkyMap(skyFrame);
                    SkyState("Live · UART " + port, true);
                }
                else if (skyAge.ElapsedMilliseconds >= 15000)
                {
                    ClearSky("No fresh NAV-SAT");
                    PauseSky("No fresh NAV-SAT. Check the receiver stream.");
                }
                else if (skyAge.ElapsedMilliseconds >= 6000)
                    ClearSky("Waiting for fresh NAV-SAT");
                else if (skyFrame == null)
                    SkyState("Listening on UART " + port, false);
            }
            catch (Exception ex)
            {
                if (visit != skyGeneration || !IsDeviceSessionCurrent(card, generation)) return;
                ClearSky("Receiver unavailable");
                PauseSky("Receiver busy or unavailable");
                Log("Sky map paused. " + ex.Message);
            }
            finally { skyReading = false; }
        }
    }
}
