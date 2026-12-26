// SPDX-License-Identifier: BSD-3-Clause
using Microsoft.Win32;
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using TimeCardRemote;

namespace TimeCardControlCenter
{
    internal sealed class RemoteWindow : Window
    {
        private readonly TextBox host = new TextBox(), helper = new TextBox();
        private readonly ComboBox platform = new ComboBox(), cards = new ComboBox(), action = new ComboBox();
        private readonly TextBox args = new TextBox(), confirm = new TextBox(), detail = new TextBox();
        private readonly TextBlock status = new TextBlock(), clock = new TextBlock(), reviewText = new TextBlock();
        private readonly CheckBox control = new CheckBox { Content = "Allow reviewed hardware changes" };
        private readonly Button connect = new Button { Content = "Connect" }, prepare = new Button { Content = "Review change" }, apply = new Button { Content = "Apply once" }, cancel = new Button { Content = "Cancel review" };
        private readonly DispatcherTimer timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
        private readonly Func<string, string, bool, IRemoteTransport> factory;
        private IRemoteTransport transport;
        private string selected, token;
        private long deadline;
        private int generation;
        private bool busy, updating;
        private Dictionary<string, object> snapshot;
        private static readonly string[] Helpers = {
            "C:/Users/USERNAME/AppData/Local/Microsoft/WindowsApps/TimeCardRemoteBridge.exe",
            "/Applications/TimeCardTerminalBridge.app/Contents/MacOS/timecard-terminal-bridge",
            "/usr/local/bin/timecard-remote-bridge", "/usr/local/bin/timecard-remote-bridge" };
        public RemoteWindow() : this((host, helper, control) => new RemoteSSH(host, helper, control)) { }
        internal RemoteWindow(Func<string, string, bool, IRemoteTransport> factory)
        {
            this.factory = factory;
            Title = "Remote Time Card"; Width = 980; Height = 780; MinWidth = 700; MinHeight = 600;
            Background = new SolidColorBrush(Color.FromRgb(12, 23, 37)); Foreground = Brushes.White;
            var root = new StackPanel { Margin = new Thickness(22) };
            Content = new ScrollViewer { Content = root, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
            var top = new StackPanel(); root.Children.Add(top);
            top.Children.Add(new TextBlock { Text = "Remote Time Card", FontSize = 27, FontWeight = FontWeights.SemiBold });
            top.Children.Add(new TextBlock { Text = "Connect to a Windows, macOS or Linux hardware host using its trusted SSH identity.", TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 8, 0, 14) });
            platform.ItemsSource = new[] { "Windows host", "macOS host", "Linux host", "Linux ADVA monitor (read-only snapshots)" }; platform.SelectedIndex = 0;
            platform.SelectionChanged += (s, e) => {
                helper.Text = Helpers[platform.SelectedIndex];
                if (platform.SelectedIndex == 3) control.IsChecked = false;
                UpdateControls();
            };
            helper.Text = Helpers[0];
            Row(top, "Hardware host (SSH alias or user@address)", host);
            Row(top, "Host operating system", platform); Row(top, "Absolute helper path on the hardware host", helper);
            top.Children.Add(control);
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 10, 0, 10) };
            buttons.Children.Add(connect); var disconnect = new Button { Content = "Disconnect", Margin = new Thickness(8, 0, 0, 0) }; buttons.Children.Add(disconnect);
            var export = new Button { Content = "Export snapshot", Margin = new Thickness(8, 0, 0, 0) }; buttons.Children.Add(export); top.Children.Add(buttons);
            connect.Click += async (s, e) => await Connect(); disconnect.Click += (s, e) => Disconnect("Disconnected. Reconnect explicitly."); export.Click += (s, e) => Export();
            Row(top, "Remote card", cards); cards.DisplayMemberPath = "Name"; cards.SelectionChanged += async (s, e) => { if (!updating && !busy && cards.SelectedItem is RemoteCard) { selected = ((RemoteCard)cards.SelectedItem).Id; ClearReview(); await Refresh(); } };
            status.TextWrapping = TextWrapping.Wrap; top.Children.Add(status);
            clock.FontSize = 25; clock.FontFamily = new FontFamily("Consolas"); clock.Margin = new Thickness(0, 12, 0, 12); top.Children.Add(clock);
            detail.IsReadOnly = true; detail.FontFamily = new FontFamily("Consolas"); detail.TextWrapping = TextWrapping.Wrap;
            detail.Height = 230; detail.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
            detail.Background = Brushes.Transparent; detail.Foreground = Brushes.White; root.Children.Add(detail);
            var bottom = new StackPanel { Margin = new Thickness(0, 12, 0, 0), Visibility = Visibility.Collapsed }; root.Children.Add(bottom);
            control.Checked += (s, e) => bottom.Visibility = Visibility.Visible;
            control.Unchecked += (s, e) => bottom.Visibility = Visibility.Collapsed;
            Row(bottom, "Hardware action", action); Row(bottom, "Arguments (comma separated)", args);
            bottom.Children.Add(new TextBlock { Text = "Source: ID. SMA: connector, input/output/disabled, function ID. Frequency: counter, integration seconds.", TextWrapping = TextWrapping.Wrap });
            bottom.Children.Add(prepare); prepare.Click += async (s, e) => await Prepare();
            reviewText.TextWrapping = TextWrapping.Wrap; reviewText.Margin = new Thickness(0, 8, 0, 6); bottom.Children.Add(reviewText);
            Row(bottom, "Type APPLY after reviewing the target and effects", confirm); bottom.Children.Add(apply); apply.Click += async (s, e) => await Apply();
            bottom.Children.Add(cancel); cancel.Click += async (s, e) => await CancelReview();
            confirm.TextChanged += (s, e) => UpdateControls(); args.TextChanged += (s, e) => ClearReview(); action.SelectionChanged += (s, e) => ClearReview();
            timer.Tick += async (s, e) => {
                if (!busy && token != null && Stopwatch.GetTimestamp() > deadline) await CancelReview();
                else if (!busy && token == null && !cards.IsDropDownOpen) await Refresh();
                else UpdateControls();
            };
            Closed += (s, e) => Disconnect("Closed."); UpdateControls();
            status.Text = "Read-only until you explicitly allow reviewed changes. Authentication uses existing OpenSSH keys and known hosts; no passwords are saved.";
        }
        private static void Row(Panel panel, string label, Control field)
        {
            panel.Children.Add(new Label { Content = label, Target = field, Foreground = Brushes.White, Padding = new Thickness(0, 7, 0, 3) });
            field.MinHeight = 27; panel.Children.Add(field);
        }
        private void UpdateControls()
        {
            bool connected = transport != null; host.IsEnabled = helper.IsEnabled = platform.IsEnabled = !connected && !busy;
            control.IsEnabled = platform.IsEnabled && platform.SelectedIndex != 3;
            connect.IsEnabled = !connected && !busy; cards.IsEnabled = connected && !busy && token == null;
            bool liveCard = snapshot != null && Json.Value(snapshot, "connected") is bool && (bool)Json.Value(snapshot, "connected");
            prepare.IsEnabled = connected && liveCard && !busy && selected != null && control.IsChecked == true && action.SelectedItem != null;
            apply.IsEnabled = connected && !busy && token != null && confirm.Text == "APPLY" && Stopwatch.GetTimestamp() <= deadline;
            cancel.IsEnabled = connected && !busy && token != null;
            args.IsEnabled = action.IsEnabled = connected && !busy && token == null;
        }
        private void ClearReview() { token = null; confirm.Text = ""; reviewText.Text = ""; UpdateControls(); }
        private void Disconnect(string message)
        {
            generation++; timer.Stop(); var previous = transport; transport = null; if (previous != null) previous.Dispose();
            busy = false; selected = null; ClearReview(); snapshot = null; cards.ItemsSource = null; action.ItemsSource = null;
            clock.Text = "No live remote data"; detail.Text = ""; status.Text = message; UpdateControls();
        }
        private async Task Connect()
        {
            if (busy || transport != null) return;
            busy = true; UpdateControls(); int current = ++generation;
            try
            {
                string targetHost = host.Text.Trim(), targetHelper = helper.Text; bool allowControl = control.IsChecked == true;
                bool monitorLinux = platform.SelectedIndex == 3;
                var started = await Task.Run(() => monitorLinux ?
                    (IRemoteTransport)new LinuxSnapshotSSH(targetHost, targetHelper) :
                    factory(targetHost, targetHelper, allowControl));
                if (current != generation) { started.Dispose(); return; }
                transport = started; busy = false; await Refresh(); if (transport != null) timer.Start();
            }
            catch (Exception ex) { if (current == generation) Disconnect("Connection failed: " + Json.Clean(ex.Message)); }
        }
        private async Task Refresh()
        {
            if (transport == null || busy) return;
            busy = true; UpdateControls(); int current = generation; var session = transport;
            var request = Json.Object("op", "snapshot"); if (selected != null) request["service"] = selected;
            try
            {
                var data = await Task.Run(() => session.Request(request));
                if (current != generation) return;
                Json.ValidateSnapshot(data, selected); snapshot = data;
                var inventory = Json.Array(Json.Value(data, "cards")).Select(c => new RemoteCard { Id = Json.Text(Json.Map(c), "id"), Name = Json.Clean(Json.Text(Json.Map(c), "name")) }).ToList();
                updating = true;
                var previous = cards.ItemsSource as List<RemoteCard>;
                if (previous == null || !previous.Select(c => c.Id + "\n" + c.Name).SequenceEqual(inventory.Select(c => c.Id + "\n" + c.Name)))
                    cards.ItemsSource = inventory;
                else inventory = previous;
                if ((bool)Json.Value(data, "connected")) selected = Json.Text(data, "service");
                cards.SelectedItem = inventory.FirstOrDefault(c => c.Id == selected); updating = false;
                if (!(bool)Json.Value(data, "connected"))
                {
                    clock.Text = inventory.Count == 0 ? "No active Time Card" : "Select an available card";
                    detail.Text = Json.Clean(string.Join(Environment.NewLine, Json.Array(Json.Value(data, "errors")).OfType<string>()));
                    action.ItemsSource = null;
                    status.Text = "SSH connected. No card is selected or the selected card disappeared. No fallback was selected.";
                    return;
                }
                clock.Text = Json.Text(data, "phc_seconds") + "." + Convert.ToUInt32(Json.Value(data, "phc_nanoseconds"), CultureInfo.InvariantCulture).ToString("D9", CultureInfo.InvariantCulture) + " (raw PHC)";
                status.Text = "Received " + DateTime.Now.ToString("T", CultureInfo.CurrentCulture) + " from " + host.Text + ". Raw PHC epoch is unqualified; SSH delay is not timing accuracy.";
                detail.Text = Describe(data);
                var advertised = Json.Array(Json.Value(data, "actions")).OfType<string>().ToList();
                if (!data.ContainsKey("actions")) advertised.AddRange(new[] { "source", "sma", "frequency" });
                var old = action.SelectedItem as string; action.ItemsSource = advertised.Where(a => new[] { "source", "sma", "frequency" }.Contains(a)).ToList(); action.SelectedItem = old;
            }
            catch (Exception ex) { if (current == generation) Disconnect("Remote read failed: " + Json.Clean(ex.Message)); }
            finally { if (current == generation) { busy = false; UpdateControls(); } }
        }
        private async Task Prepare()
        {
            if (!prepare.IsEnabled) return; ClearReview(); busy = true; UpdateControls(); int current = generation; var session = transport;
            var request = Json.Object("op", "prepare", "service", selected, "action", (string)action.SelectedItem, "args", args.Text.Split(',').Select(a => a.Trim()).ToArray());
            try
            {
                var data = await Task.Run(() => session.Request(request)); if (current != generation) return;
                var review = Json.Map(Json.Value(data, "review")); int seconds = Convert.ToInt32(Json.Value(review, "expires_seconds"), CultureInfo.InvariantCulture);
                if (Json.Text(review, "service") != selected || seconds < 1 || seconds > 120 || string.IsNullOrEmpty(Json.Text(review, "token"))) throw new InvalidDataException("Mismatched review; nothing was applied.");
                status.Text = "Review pending. Monitoring is paused; the displayed sample is historical until the review finishes.";
                token = Json.Text(review, "token"); deadline = Stopwatch.GetTimestamp() + seconds * Stopwatch.Frequency;
                reviewText.Text = Json.Clean(Json.Text(review, "summary") + "\n" + Json.Text(review, "detail"));
            }
            catch (Exception ex) { if (current == generation) { ClearReview(); status.Text = "Review failed: " + Json.Clean(ex.Message); } }
            finally { if (current == generation) { busy = false; UpdateControls(); } }
        }
        private async Task Apply()
        {
            if (!apply.IsEnabled) return;
            var request = Json.Object("op", "apply", "service", selected, "token", token); ClearReview(); busy = true; UpdateControls(); int current = generation; var session = transport;
            try { await Task.Run(() => session.Request(request)); if (current == generation) status.Text = "Remote operation completed once. Reading current state."; }
            catch (Exception ex) { if (current == generation) { Disconnect("Remote change failed or its outcome is unknown. Inspect the card before retrying. " + Json.Clean(ex.Message)); return; } }
            finally { if (current == generation) { busy = false; UpdateControls(); } }
            if (current == generation) await Refresh();
        }
        private async Task CancelReview()
        {
            if (transport == null || busy || token == null) return;
            busy = true; UpdateControls(); int current = generation; var session = transport;
            try
            {
                await Task.Run(() => session.Request(Json.Object("op", "cancel")));
                if (current == generation) { ClearReview(); status.Text = "Review canceled. No change was applied. Monitoring resumed."; }
            }
            catch (Exception ex) { if (current == generation) Disconnect("Review cancellation failed. No apply was sent. " + Json.Clean(ex.Message)); }
            finally { if (current == generation) { busy = false; UpdateControls(); } }
            if (current == generation) await Refresh();
        }
        private static string Describe(Dictionary<string, object> data)
        {
            var lines = new List<string>();
            foreach (var field in new[] { "board", "serial", "platform", "driver", "layout", "clock_sync", "gnss_fix", "satellites_seen", "satellites_locked", "sample_window_ns" })
                lines.Add(field.Replace('_', ' ') + ": " + Convert.ToString(Json.Value(data, field) ?? "Unavailable", CultureInfo.InvariantCulture));
            lines.Add("Clock source: " + (Json.Text(Json.Map(Json.Value(data, "clock")), "name") ?? "Unavailable"));
            var adva = Json.Map(Json.Value(data, "adva"));
            if (adva.Count != 0)
            {
                var ptm = Json.Map(Json.Value(adva, "ptm"));
                var pps = Json.Map(Json.Value(adva, "pps"));
                lines.Add("\nADVA   /   " + Json.Text(adva, "pci_id") + "   " + Json.Text(adva, "address") + "   " + Json.Text(adva, "phc"));
                lines.Add("PCIe PTM   " + Json.Text(ptm, "state"));
                if (ptm.ContainsKey("errno")) lines.Add("Linux errno " + ptm["errno"]);
                if (ptm.ContainsKey("phc_ns"))
                {
                    lines.Add("PHC   " + ptm["phc_ns"] + " ns   /   host realtime   " + Json.Value(ptm, "realtime_ns") + " ns");
                    lines.Add("Raw PHC minus host   " + Json.Value(ptm, "phc_minus_realtime_ns") + " ns   (epoch unqualified)");
                }
                lines.Add("PPS   " + Json.Text(pps, "state") + "   " + Json.Text(pps, "device"));
                if (pps.ContainsKey("timestamp")) lines.Add("Last assert   " + pps["timestamp"] + "   /   sequence " + Json.Value(pps, "sequence"));
                if (adva.ContainsKey("vectors")) lines.Add("PCI vectors   " + adva["vectors"] + "   /   CPLD   " + (Json.Text(adva, "cpld") ?? "Unavailable"));
                if (adva.ContainsKey("ethernet")) lines.Add("Ethernet   " + adva["ethernet"]);
                foreach (var item in Json.Array(Json.Value(adva, "interfaces")))
                {
                    var n = Json.Map(item);
                    lines.Add(Json.Text(n, "name") + "   " + Json.Text(n, "state") + "   RX/TX errors   " +
                        Json.Value(n, "rx_errors") + " / " + Json.Value(n, "tx_errors"));
                }
            }
            if (adva.Count == 0 || Json.Array(Json.Value(data, "sma")).Length > 0) lines.Add("\nSMA routing");
            foreach (var route in Json.Array(Json.Value(data, "sma")))
            {
                var r = Json.Map(route); lines.Add("SMA " + Json.Value(r, "connector") + ": " + Json.Text(r, "direction") + " / " + Json.Text(r, "function_name"));
            }
            if (adva.Count == 0 || Json.Array(Json.Value(data, "frequency")).Length > 0) lines.Add("\nFrequency counters");
            foreach (var counter in Json.Array(Json.Value(data, "frequency")))
            {
                var f = Json.Map(counter); lines.Add("Counter " + Json.Value(f, "counter") + ": " + (Json.Value(f, "measurement_hz") ?? "Unavailable") + " Hz (" + Json.Text(f, "state") + ")");
            }
            lines.Add("\n" + Json.Text(data, "time_qualification"));
            foreach (var error in Json.Array(Json.Value(data, "errors"))) lines.Add("Notice: " + error);
            return Json.Clean(string.Join("\n", lines));
        }
        private void Export()
        {
            if (snapshot == null) return;
            var dialog = new SaveFileDialog { Filter = "JSON snapshot|*.json", FileName = "TimeCard-remote-snapshot.json" };
            if (dialog.ShowDialog(this) == true)
            {
                try { File.WriteAllText(dialog.FileName, Json.Serializer().Serialize(Json.Object("host", host.Text, "received_at", DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture), "snapshot", snapshot))); }
                catch (Exception ex) { status.Text = "Snapshot export failed: " + Json.Clean(ex.Message); }
            }
        }
        private sealed class RemoteCard { public string Id { get; set; } public string Name { get; set; } }
    }
}
