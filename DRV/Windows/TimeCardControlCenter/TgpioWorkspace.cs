// Copyright (c) 2026 Ahmad Byagowi.
using Microsoft.Win32;
using System;
using System.Collections.ObjectModel;
using System.Globalization;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Media;
using System.Windows.Markup;
using System.Windows.Threading;

namespace TimeCardControlCenter
{
    // TGPIO is independent of PCIe card selection. A motherboard can expose
    // these two pins even when no Time Card is installed or ACPI is absent.
    public sealed partial class TgpioWorkspace : UserControl, IDisposable
    {
        private sealed class PinEditor
        {
            internal ComboBox Direction, Edge;
            internal TextBox Period, Duty, Delay, Phase, Width;
            internal CheckBox Align;
            internal TextBlock State, Statistics;
            internal Button Apply, Pulse, Shift, Invert, Stop;
            internal StackPanel OneShot;
            internal readonly TgpioWaveform Trace = new TgpioWaveform { Height = 115, UnitLabel = "ns interval" };
        }
        private readonly PinEditor[] pins = new PinEditor[2];
        private readonly ObservableCollection<TgpioTimestampRecord> timestamps = new ObservableCollection<TgpioTimestampRecord>();
        private readonly ObservableCollection<TgpioTdcRecord> measurements = new ObservableCollection<TgpioTdcRecord>();
        private readonly ObservableCollection<string> journal = new ObservableCollection<string>();
        private readonly SemaphoreSlim io = new SemaphoreSlim(1, 1);
        private readonly DispatcherTimer timer;
        private readonly TextBlock status = Text("Connect to inspect the installed TGPIO driver. Pins remain unchanged until you apply a configuration.");
        private readonly TextBlock information = Text("Motherboard timed I/O", 14);
        private readonly TextBlock tdcStats = Text("No TDC measurements yet.");
        private readonly TextBlock clockStatus = Text("Raw ART timestamps are preserved in every log.");
        private readonly Button connect, disconnect;
        private Button stopAll, armTdc;
        private readonly ComboBox startPin = Choice("TDC Start pin", "TGPIO 0", "TGPIO 1");
        private readonly ComboBox clockMode = Choice("TGPIO clock mode", "Raw ART", "Adjustable ART clock", "Windows UTC pairing");
        private readonly TextBox cable = Entry("Cable correction in nanoseconds", "0"), poll = Entry("Capture polling in milliseconds", "10"),
            history = Entry("Log history limit", "2000"), expected = Entry("Expected input period in nanoseconds", "1000000000"),
            clockOffset = Entry("Adjustable clock offset in nanoseconds", "0"), rateTrim = Entry("Clock rate trim in parts per billion", "0");
        private readonly CheckBox tdc = new CheckBox { Content = "Measure bipolar Stop minus Start", Margin = new Thickness(0, 8, 0, 8) },
            retain = new CheckBox { Content = "Leave outputs running on an explicit Disconnect", Margin = new Thickness(0, 8, 0, 8) },
            verbose = new CheckBox { Content = "Log every capture and conversion", Margin = new Thickness(0, 8, 0, 8) };
        private readonly TgpioWaveform tdcTrace = new TgpioWaveform { Height = 160, UnitLabel = "ns, Stop minus Start" };
        private TgpioSettings settings = new TgpioSettings();
        private TgpioClient client;
        private TgpioAnalysis analysis;
        private TgpioClock clock;
        private TgpioSnapshot latest;
        private readonly TgpioPinSettings[] appliedPins = new TgpioPinSettings[2];
        private bool disposed, busy, polling;
        private long skippedPolls;
        private readonly long[] activityTicks = new long[2];
        private readonly DateTime[] activityEpochs = new DateTime[2];
        public TgpioWorkspace()
        {
            Resources.Add(typeof(TabItem), XamlReader.Parse(@"<Style xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' TargetType='TabItem'>
              <Setter Property='Foreground' Value='{DynamicResource TextBrush}'/>
              <Setter Property='Background' Value='{DynamicResource PanelRaisedBrush}'/>
              <Setter Property='BorderBrush' Value='{DynamicResource BorderBrush}'/>
              <Setter Property='Margin' Value='0,0,6,0'/>
              <Setter Property='Template'><Setter.Value><ControlTemplate TargetType='TabItem'>
                <Border Background='{TemplateBinding Background}' BorderBrush='{TemplateBinding BorderBrush}' BorderThickness='1' CornerRadius='7' Padding='{TemplateBinding Padding}'>
                  <ContentPresenter ContentSource='Header' HorizontalAlignment='Center' VerticalAlignment='Center'/>
                </Border>
              </ControlTemplate></Setter.Value></Setter>
              <Style.Triggers>
                <Trigger Property='IsSelected' Value='True'><Setter Property='BorderBrush' Value='{DynamicResource AccentBrush}'/><Setter Property='Foreground' Value='{DynamicResource AccentBrush}'/></Trigger>
                <Trigger Property='IsKeyboardFocusWithin' Value='True'><Setter Property='BorderBrush' Value='{DynamicResource CyanBrush}'/></Trigger>
              </Style.Triggers>
            </Style>"));
            var body = new StackPanel { Margin = new Thickness(26, 24, 26, 24) };
            body.Children.Add(Text("TGPIO Control Panel", 28));
            body.Children.Add(Text("Capture, generate and compare hardware-timed signals on the two motherboard pins.", 13));
            var toolbar = new WrapPanel { Margin = new Thickness(0, 14, 0, 8) };
            connect = Action("Connect TGPIO", ConnectAsync);
            disconnect = Action("Disconnect", DisconnectAsync); disconnect.IsEnabled = false;
            toolbar.Children.Add(connect); toolbar.Children.Add(disconnect);
            stopAll = Action("Stop my pins", () => RunAsync(() => client.StopAll(), true)); toolbar.Children.Add(stopAll);
            toolbar.Children.Add(Action("Reset statistics", ResetAsync));
            toolbar.Children.Add(Action("Save settings", SaveAsync));
            body.Children.Add(toolbar); body.Children.Add(status); body.Children.Add(information);
            var tabs = new TabControl { Margin = new Thickness(0, 16, 0, 0), Background = Brushes.Transparent, BorderThickness = new Thickness(0) };
            tabs.Items.Add(Tab("Pin controls", BuildPins()));
            tabs.Items.Add(Tab("Paired outputs", BuildPair()));
            tabs.Items.Add(Tab("Timestamp log", BuildTimestamps()));
            tabs.Items.Add(Tab("TDC", BuildTdc()));
            tabs.Items.Add(Tab("Clock & calibration", BuildClock()));
            tabs.Items.Add(Tab("Settings & activity", BuildSettings()));
            body.Children.Add(tabs);
            Content = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = body };
            timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(settings.PollMilliseconds) };
            timer.Tick += Poll;
            try { settings = TgpioSettingsStore.Load(TgpioSettingsStore.DefaultPath); }
            catch (Exception ex) { Log("Settings were not loaded: " + ex.Message); }
            LoadEditors(); UpdateControls();
            AutomationProperties.SetName(this, "TGPIO Control Panel");
        }
        private static TextBlock Text(string text, double size = 12)
        {
            var block = new TextBlock { Text = text, FontSize = size, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 4) };
            block.SetResourceReference(TextBlock.ForegroundProperty, "TextBrush"); return block;
        }
        private static TextBox Entry(string name, string initial)
        {
            var entry = new TextBox { Text = initial, MinWidth = 115, Margin = new Thickness(0, 0, 0, 8) };
            AutomationProperties.SetName(entry, name); return entry;
        }
        private static ComboBox Choice(string name, params string[] options)
        {
            var combo = new ComboBox { MinWidth = 140, Margin = new Thickness(0, 0, 0, 8), SelectedIndex = 0 };
            foreach (string option in options) combo.Items.Add(option);
            AutomationProperties.SetName(combo, name); return combo;
        }
        private Button Action(string caption, Func<Task> action)
        {
            var button = new Button { Content = caption, Margin = new Thickness(0, 0, 8, 8), Padding = new Thickness(13, 8, 13, 8) };
            button.SetResourceReference(StyleProperty, "SecondaryButton");
            AutomationProperties.SetName(button, caption);
            button.Click += async (s, e) => { try { await action(); } catch (Exception ex) { Failure(ex); } };
            return button;
        }
        private static TabItem Tab(string caption, UIElement content)
        {
            return new TabItem { Header = caption, Padding = new Thickness(12, 8, 12, 8),
                Content = new Border { Padding = new Thickness(4, 18, 4, 4), Child = content } };
        }
        private static void Field(Panel panel, string name, UIElement control) { panel.Children.Add(Text(name)); panel.Children.Add(control); }
        private UIElement BuildPins()
        {
            var grid = new Grid(); grid.ColumnDefinitions.Add(new ColumnDefinition()); grid.ColumnDefinitions.Add(new ColumnDefinition());
            for (uint i = 0; i < 2; i++)
            {
                uint block = i;
                var p = new PinEditor {
                    Direction = Choice("TGPIO " + i + " direction", "Off", "Input", "Output"),
                    Edge = Choice("TGPIO " + i + " input edge", "Rising", "Falling", "Both"),
                    Period = Entry("TGPIO " + i + " period in nanoseconds", "1000000000"),
                    Duty = Entry("TGPIO " + i + " duty percent", "50"), Delay = Entry("TGPIO " + i + " start delay in nanoseconds", "1000000000"),
                    Phase = Entry("TGPIO " + i + " phase offset in nanoseconds", "0"), Width = Entry("TGPIO " + i + " pulse width in nanoseconds", "100000000"),
                    Align = new CheckBox { Content = "Align rising edges to selected clock grid", Margin = new Thickness(0, 8, 0, 8) },
                    State = Text("Not connected"), Statistics = Text("No input samples")
                };
                pins[i] = p;
                p.Direction.SelectionChanged += (s, e) => UpdateControls();
                var column = new StackPanel { Margin = new Thickness(i == 0 ? 0 : 12, 0, i == 0 ? 12 : 0, 0) };
                column.Children.Add(Text("TGPIO " + i, 20)); column.Children.Add(p.State);
                Field(column, "Direction", p.Direction); Field(column, "Input edge", p.Edge);
                var pair = new Grid(); pair.ColumnDefinitions.Add(new ColumnDefinition()); pair.ColumnDefinitions.Add(new ColumnDefinition());
                var left = new StackPanel { Margin = new Thickness(0, 0, 8, 0) }; var right = new StackPanel(); Grid.SetColumn(right, 1);
                Field(left, "Period (ns)", p.Period); Field(right, "Duty cycle (%)", p.Duty); pair.Children.Add(left); pair.Children.Add(right); column.Children.Add(pair);
                Field(column, "Start delay (ns), at least 50 ms", p.Delay); Field(column, "Phase offset / shift (ns)", p.Phase); column.Children.Add(p.Align);
                var actions = new WrapPanel();
                p.Apply = Action("Apply pin " + i, () => ApplyPinAsync(block)); actions.Children.Add(p.Apply);
                p.Stop = Action("Stop pin " + i, () => RunAsync(() => client.Stop(block), true)); actions.Children.Add(p.Stop);
                p.Invert = Action("Correct polarity " + i, () => RunAsync(() => client.Invert(block), true)); actions.Children.Add(p.Invert);
                p.Shift = Action("Shift phase " + i, () => ShiftAsync(block)); actions.Children.Add(p.Shift);
                column.Children.Add(actions);
                p.OneShot = new StackPanel(); Field(p.OneShot, "One-shot width (ns)", p.Width);
                p.Pulse = Action("Fire one-shot " + i, () => PulseAsync(block)); p.OneShot.Children.Add(p.Pulse); column.Children.Add(p.OneShot);
                column.Children.Add(p.Statistics); column.Children.Add(p.Trace);
                Grid.SetColumn(column, (int)i); grid.Children.Add(column);
            }
            return grid;
        }
        private UIElement BuildTimestamps()
        {
            var panel = new StackPanel();
            panel.Children.Add(Text("Raw hardware timestamps", 19));
            panel.Children.Add(Text("Each block has one capture latch. Faster signals can overwrite samples between polls; missing events are counted. Individual jitter statistics use consecutive captures only. Arrival UTC is metadata, not the measured edge time."));
            panel.Children.Add(Action("Export timestamps CSV", ExportTimestampsAsync));
            panel.Children.Add(Table(timestamps, new[] { "Sequence", "Block", "Counter", "ArtTicks", "CounterDelta", "OverwrittenEvents", "IntervalNanoseconds", "PhaseNanoseconds", "ObservedUtc" }));
            return panel;
        }
        private UIElement BuildTdc()
        {
            var panel = new StackPanel(); panel.Children.Add(Text("Bipolar time-to-digital measurement", 19));
            panel.Children.Add(Text("Both pins must be inputs. Either pin arms a pair; the next edge on the other pin completes it. Repeated edges on one pin keep the latest capture. Results are signed Stop minus Start in the shared ART clock."));
            panel.Children.Add(tdc); Field(panel, "Start pin (the other pin is Stop)", startPin); Field(panel, "Subtract cable correction (ns)", cable);
            var actions = new WrapPanel(); armTdc = Action("Arm both inputs for TDC", ArmTdcAsync); actions.Children.Add(armTdc);
            actions.Children.Add(Action("Apply TDC analysis settings", ConfigureTdcAsync)); actions.Children.Add(Action("Export TDC CSV", ExportTdcAsync)); panel.Children.Add(actions);
            panel.Children.Add(tdcStats); panel.Children.Add(tdcTrace);
            panel.Children.Add(Table(measurements, new[] { "Sequence", "StartBlock", "StartArtTicks", "StopArtTicks", "SignedTicks", "RawNanoseconds", "CorrectedNanoseconds", "OverwrittenEvents", "ObservedUtc" }));
            return panel;
        }
        private UIElement BuildClock()
        {
            var panel = new StackPanel(); panel.Children.Add(Text("Clock domain & calibration", 19));
            panel.Children.Add(Text("Raw ART is an unadjusted counter. The adjustable clock adds a software offset and rate scale. Windows UTC uses a measured ART/system-time pairing. These modes do not change the Windows system clock. Frequency and grid changes affect the next explicit output arm; the signed driver does not continuously steer an already running waveform."));
            Field(panel, "Output scheduling clock", clockMode); Field(panel, "Adjustable clock offset (ns)", clockOffset); Field(panel, "Adjustable clock rate trim (ppb)", rateTrim);
            panel.Children.Add(Action("Apply clock mapping", ApplyClockAsync)); panel.Children.Add(clockStatus);
            panel.Children.Add(Text("Loopback phase calibration", 19));
            panel.Children.Add(Text("With one output connected to the other input, collect consecutive rising edges. The proposed correction is the negative mean ART-second phase. Inspect the result before applying it; this is an internal loopback calibration, not external UTC validation."));
            var actions = new WrapPanel();
            actions.Children.Add(Action("Propose correction for output 0", () => ProposeCalibrationAsync(0)));
            actions.Children.Add(Action("Propose correction for output 1", () => ProposeCalibrationAsync(1))); panel.Children.Add(actions);
            panel.Children.Add(Text("The installed driver advertises the available hardware operations. The signed 18.0.0.4 package supports symmetric periodic output and polarity correction. Asymmetric duty, one-shot generation and live phase shifts require a qualified driver extension; their controls stay disabled on 18.0.0.4."));
            return panel;
        }
        private UIElement BuildSettings()
        {
            var panel = new StackPanel(); Field(panel, "Capture polling (ms)", poll); Field(panel, "Maximum retained rows per log", history);
            Field(panel, "Expected input period for signal-loss indication (ns)", expected); panel.Children.Add(retain); panel.Children.Add(verbose);
            panel.Children.Add(Text("Unexpected disconnects stop pins owned by this session. Read-only sessions do not stop other sessions. Saved settings never arm pins automatically at launch."));
            var actions = new WrapPanel(); actions.Children.Add(Action("Export settings", ExportSettingsAsync)); actions.Children.Add(Action("Import settings", ImportSettingsAsync));
            actions.Children.Add(Action("Apply capture settings", SaveAsync)); actions.Children.Add(Action("Export activity log", ExportJournalAsync)); panel.Children.Add(actions);
            var log = new ListBox { ItemsSource = journal, Height = 270, Background = Brushes.Transparent, Foreground = Brushes.LightGray, FontFamily = new FontFamily("Consolas") };
            AutomationProperties.SetName(log, "TGPIO activity log"); panel.Children.Add(log); return panel;
        }
        private static DataGrid Table(object source, string[] properties)
        {
            var table = new DataGrid { ItemsSource = (System.Collections.IEnumerable)source, AutoGenerateColumns = false,
                IsReadOnly = true, CanUserAddRows = false, CanUserDeleteRows = false, Height = 280, EnableRowVirtualization = true,
                Background = new SolidColorBrush(Color.FromRgb(12, 27, 42)), Foreground = Brushes.LightGray, RowBackground = new SolidColorBrush(Color.FromRgb(12, 27, 42)),
                AlternatingRowBackground = new SolidColorBrush(Color.FromRgb(18, 35, 50)), GridLinesVisibility = DataGridGridLinesVisibility.Horizontal,
                HorizontalGridLinesBrush = new SolidColorBrush(Color.FromRgb(35, 61, 82)), HeadersVisibility = DataGridHeadersVisibility.Column };
            var headers = new Style(typeof(System.Windows.Controls.Primitives.DataGridColumnHeader));
            headers.Setters.Add(new Setter(Control.BackgroundProperty, new DynamicResourceExtension("PanelRaisedBrush")));
            headers.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("TextBrush")));
            headers.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(8))); table.ColumnHeaderStyle = headers;
            foreach (string property in properties)
                table.Columns.Add(new DataGridTextColumn { Header = property, Binding = new Binding(property) { StringFormat = property == "ObservedUtc" ? "{0:O}" : "{0}" } });
            return table;
        }
        internal bool HasSession { get { return client != null || busy || disposed; } }
        internal async Task ConnectAfterSetupAsync()
        {
            try { await ConnectAsync(); }
            catch (Exception ex) { Failure(ex); }
        }
        private async Task ConnectAsync()
        {
            if (HasSession) return;
            busy = true; connect.IsEnabled = false;
            try
            {
                var opened = await Task.Run(() => new TgpioClient());
                if (disposed) { opened.Dispose(); return; }
                client = opened;
                analysis = new TgpioAnalysis(client.Information.ArtFrequencyHz); clock = new TgpioClock(client.Information.ArtFrequencyHz);
                latest = await Task.Run(() => opened.Read());
                if (disposed) return;
                clock.Select(settings.ClockMode, latest.CrossTimestamp, client.Information.TscNumerator, client.Information.TscDenominator);
                if (clock.Mode == TgpioClockMode.Adjustable) clock.Adjust(latest.CrossTimestamp.ArtCycles, settings.ClockOffsetNanoseconds, settings.RateTrimPartsPerBillion);
                ConfigureAnalysis(); analysis.Process(latest); timestamps.Clear(); measurements.Clear(); skippedPolls = 0;
                for (int i = 0; i < 2; i++) { activityTicks[i] = Stopwatch.GetTimestamp(); activityEpochs[i] = DateTime.MinValue; }
                bool writable = (client.Access & BrokerAccess.Configure) != 0;
                information.Text = string.Format(CultureInfo.InvariantCulture,
                    "Driver {0} | ART {1:N0} Hz | {2:0.###} ns/tick | {3} block(s) | {4} | {5}", client.Information.DriverVersion,
                    client.Information.ArtFrequencyHz, client.Information.ResolutionNanoseconds, client.Information.BlockCount,
                    writable ? "Configuration allowed" : "Read-only access", client.Information.HypervisorPresent ? "Hypervisor active. Verify timing externally before relying on absolute start times." : "Bare-metal timing");
                UpdateControls();
                disconnect.IsEnabled = true; polling = true; timer.Interval = TimeSpan.FromMilliseconds(settings.PollMilliseconds); timer.Start();
                status.Text = "Connected. Capture monitoring is running; hardware configuration is unchanged."; Log(status.Text); UpdateSnapshot(latest);
            }
            catch { if (client != null) { client.Dispose(); client = null; } throw; }
            finally { busy = false; UpdateControls(); }
        }
        private void UpdateControls()
        {
            bool connected = client != null;
            bool writable = connected && (client.Access & BrokerAccess.Configure) != 0;
            if (connect != null) connect.IsEnabled = !connected && !busy;
            if (disconnect != null) disconnect.IsEnabled = connected;
            if (stopAll != null) stopAll.IsEnabled = writable;
            UpdatePair();
            if (armTdc != null) armTdc.IsEnabled = writable && client.Information.BlockCount == 2;
            for (int i = 0; i < pins.Length; i++)
            {
                PinEditor pin = pins[i]; if (pin == null || pin.Apply == null) continue;
                bool present = connected && i < client.Information.BlockCount;
                pin.Apply.IsEnabled = present && writable && (pin.Direction.SelectedIndex != (int)TgpioDirection.Output || Has(TgpioFeatures.PeriodicOutput));
                if (pin.Stop != null) pin.Stop.IsEnabled = present && writable;
                if (pin.Invert != null) pin.Invert.IsEnabled = present && writable && Has(TgpioFeatures.InvertOutput);
                if (pin.Shift != null)
                {
                    pin.Shift.Visibility = Has(TgpioFeatures.PhaseAdjustment) ? Visibility.Visible : Visibility.Collapsed;
                    pin.Shift.IsEnabled = present && writable && Has(TgpioFeatures.PhaseAdjustment);
                }
                if (pin.OneShot != null) pin.OneShot.Visibility = Has(TgpioFeatures.OneShot) ? Visibility.Visible : Visibility.Collapsed;
                if (pin.Pulse != null) pin.Pulse.IsEnabled = present && writable && Has(TgpioFeatures.OneShot);
                pin.Duty.IsReadOnly = !Has(TgpioFeatures.AsymmetricDuty);
                pin.Duty.ToolTip = Has(TgpioFeatures.AsymmetricDuty) ? "Hardware-timed duty cycle" : "The signed driver supports 50% duty only";
            }
        }
        private bool Has(TgpioFeatures feature) { return client != null && (client.Information.Features & feature) != 0; }
        private async Task DisconnectAsync()
        {
            timer.Stop(); polling = false;
            await io.WaitAsync();
            try
            {
                if (client == null) return;
                uint retainMask = retain.IsChecked == true && (client.Access & BrokerAccess.Configure) != 0 ? (client.Information.BlockCount == 1 ? 1u : 3u) : 0u;
                TgpioClient closing = client; client = null;
                await Task.Run(() => closing.Close(retainMask));
                status.Text = retainMask == 0 ? "Disconnected. Pins owned by this session were stopped." : "Disconnected. Owned outputs were explicitly left running.";
                Log(status.Text);
            }
            finally { io.Release(); UpdateControls(); }
        }
        private async void Poll(object sender, EventArgs e)
        {
            if (!polling || client == null || disposed) return;
            if (!await io.WaitAsync(0)) { skippedPolls++; return; }
            try
            {
                TgpioSnapshot snapshot = await Task.Run(() => client.Read());
                if (disposed) return;
                latest = snapshot; TgpioAnalysisBatch batch = analysis.Process(snapshot);
                foreach (uint block in batch.ResetBlocks) Log("Capture epoch changed on pin " + block + ". Pending TDC pair discarded.");
                foreach (TgpioTimestampRecord row in batch.Timestamps)
                {
                    activityTicks[row.Block] = Stopwatch.GetTimestamp();
                    AddBounded(timestamps, row); if (row.IntervalNanoseconds.HasValue) pins[row.Block].Trace.Add(row.IntervalNanoseconds.Value);
                    if (row.OverwrittenEvents > 0 || verbose.IsChecked == true)
                        Log(string.Format(CultureInfo.InvariantCulture, "Capture pin={0} ART={1} counter={2} overwritten={3}", row.Block, row.ArtTicks, row.Counter, row.OverwrittenEvents));
                }
                foreach (TgpioTdcRecord row in batch.Measurements) { AddBounded(measurements, row); tdcTrace.Add(row.CorrectedNanoseconds); }
                UpdateSnapshot(snapshot);
            }
            catch (Exception ex)
            {
                timer.Stop(); polling = false;
                TgpioClient failed = client; client = null; if (failed != null) failed.Abort();
                UpdateControls(); Failure(ex);
                Log("The monitoring connection was closed; the broker will retire pins owned by that connection.");
            }
            finally { io.Release(); }
        }
        private void UpdateSnapshot(TgpioSnapshot snapshot)
        {
            UpdatePairState();
            for (uint i = 0; i < 2; i++)
            {
                if (i >= client.Information.BlockCount)
                {
                    pins[i].State.Text = "Unavailable on this motherboard";
                    pins[i].Statistics.Text = "";
                    continue;
                }
                TgpioBlockStatus b = snapshot.Blocks[i];
                string edge = ((b.Control >> 2) & 3) == 0 ? "rising" : ((b.Control >> 2) & 3) == 1 ? "falling" : "both";
                pins[i].State.Text = b.Direction == TgpioDirection.Off ?
                    (b.TrackedHigh ? "Off: latch high. Reapplying output may start high immediately." : "Off: pin disarmed") :
                    b.Direction == TgpioDirection.Input ?
                    string.Format(CultureInfo.InvariantCulture, "Input: {0} edges | event counter {1}", edge, b.EventCount) :
                    string.Format(CultureInfo.InvariantCulture, "Hardware output | ART period {0:0.###} ns | tracked level {1}",
                        (decimal)b.Interval * 2 * 1000000000m / client.Information.ArtFrequencyHz, b.TrackedHigh ? "high" : "low");
                TgpioStatistics s = analysis.Intervals(i);
                DateTime epoch = analysis.StartedUtc(i);
                if (activityEpochs[i] != epoch) { activityEpochs[i] = epoch; activityTicks[i] = Stopwatch.GetTimestamp(); }
                double ageMilliseconds = (Stopwatch.GetTimestamp() - activityTicks[i]) * 1000.0 / Stopwatch.Frequency;
                bool stalled = b.Direction == TgpioDirection.Input && epoch != DateTime.MinValue &&
                    ageMilliseconds > (double)(settings.ExpectedInputPeriodNanoseconds * 3 / 1000000m);
                pins[i].Statistics.Text = Stats("Intervals", s) + "\nOverwritten: " + analysis.Overwritten(i) + (stalled ? " | Input signal stalled" : "");
            }
            tdcStats.Text = client.Information.BlockCount < 2 ? "TDC requires two timing blocks." :
                Stats("TDC (ns)", analysis.TdcStatistics) + string.Format(CultureInfo.InvariantCulture,
                "\nResolution {0:0.###} ns/tick | overwritten {1} | {2} | skipped polls {3}", client.Information.ResolutionNanoseconds,
                analysis.TdcOverwrittenEvents, analysis.TdcPending ? "Pair pending" : "Waiting for pair", skippedPolls);
            if (clock.Mode == TgpioClockMode.WindowsUtc) clock.Select(TgpioClockMode.WindowsUtc, snapshot.CrossTimestamp, client.Information.TscNumerator, client.Information.TscDenominator);
            clockStatus.Text = string.Format(CultureInfo.InvariantCulture,
                "Mode: {0} | clock {1:0.###} ns | rate {2:0.###} ppb | pairing estimate ±{3:0.###} ns", clock.Mode,
                clock.At(snapshot.CrossTimestamp.ArtCycles), clock.TrimPartsPerBillion, clock.PairingUncertaintyNanoseconds);
        }
        private static string Stats(string name, TgpioStatistics s)
        {
            if (s.Count == 0) return name + ": waiting for consecutive captures";
            return string.Format(CultureInfo.InvariantCulture, "{0}: n={1}, last={2:0.###}, min={3:0.###}, max={4:0.###}, mean={5:0.###}, SD={6:0.###}",
                name, s.Count, s.Last, s.Minimum, s.Maximum, s.Mean, s.StandardDeviation);
        }
        private async Task RunAsync(Action operation, bool changed)
        {
            if (client == null) throw new InvalidOperationException("Connect TGPIO first.");
            await io.WaitAsync();
            try
            {
                await Task.Run(operation);
                latest = await Task.Run(() => client.Read());
                if (changed) { analysis.ResetPin(0); analysis.ResetPin(1); analysis.Process(latest); }
                UpdateSnapshot(latest); status.Text = "TGPIO operation completed."; Log(status.Text);
                if (!polling) { polling = true; timer.Start(); }
            }
            finally { io.Release(); }
        }
        private async Task ApplyPinAsync(uint block)
        {
            ReadEditors(); TgpioPinSettings pin = settings.Pins[block];
            await RunAsync(() => {
                if (pin.Direction == TgpioDirection.Off) client.Stop(block);
                else if (pin.Direction == TgpioDirection.Input) client.SetInput(block, true, pin.Edge);
                else
                {
                    if (!Has(TgpioFeatures.AsymmetricDuty) && pin.DutyPercent != 50) throw new InvalidOperationException("The installed TGPIO driver supports 50% duty only.");
                    ulong high = clock.DurationCycles(pin.PeriodNanoseconds * pin.DutyPercent / 100);
                    ulong low = clock.DurationCycles(pin.PeriodNanoseconds * (100 - pin.DutyPercent) / 100);
                    client.StartOutput(block, high, low, FirstEdge(pin));
                }
            }, true);
            appliedPins[block] = pin;
            if (pin.Direction == TgpioDirection.Output)
            {
                decimal realized = ((decimal)clock.DurationCycles(pin.PeriodNanoseconds * pin.DutyPercent / 100) + clock.DurationCycles(pin.PeriodNanoseconds * (100 - pin.DutyPercent) / 100)) * 1000000000m / client.Information.ArtFrequencyHz;
                Log(string.Format(CultureInfo.InvariantCulture, "Output pin={0} requested_period_ns={1} realized_ART_period_ns={2} clock_trim_ppb={3}", block, pin.PeriodNanoseconds, realized, clock.TrimPartsPerBillion));
            }
        }
        private ulong FirstEdge(TgpioPinSettings pin)
        {
            // Fetch the clock pair immediately before arming, not from a stale UI sample.
            TgpioSnapshot now = client.Read(); decimal current = clock.At(now.CrossTimestamp.ArtCycles);
            if (clock.Mode == TgpioClockMode.WindowsUtc)
            {
                clock.Select(TgpioClockMode.WindowsUtc, now.CrossTimestamp, client.Information.TscNumerator, client.Information.TscDenominator);
                current = clock.At(now.CrossTimestamp.ArtCycles);
            }
            decimal first = current + pin.StartDelayNanoseconds;
            if (pin.AlignUtc) first = decimal.Ceiling(first / pin.PeriodNanoseconds) * pin.PeriodNanoseconds;
            first += pin.PhaseNanoseconds;
            if (first <= current + 50000000m) first += decimal.Ceiling((current + 50000000m - first + 1) / pin.PeriodNanoseconds) * pin.PeriodNanoseconds;
            return clock.ToArt(first);
        }
        private Task PulseAsync(uint block)
        {
            ReadEditors(); TgpioPinSettings pin = settings.Pins[block];
            return RunAsync(() => client.Pulse(block, clock.DurationCycles(pin.PulseNanoseconds), FirstEdge(pin)), true);
        }
        private Task ShiftAsync(uint block)
        {
            decimal ns = Number(pins[block].Phase);
            if (client == null) throw new InvalidOperationException("Connect TGPIO first.");
            long cycles = checked((long)decimal.Round(ns * client.Information.ArtFrequencyHz / 1000000000m, 0, MidpointRounding.AwayFromZero));
            return RunAsync(() => client.ShiftPhase(block, cycles), true);
        }
        private Task ArmTdcAsync()
        {
            tdc.IsChecked = true; ReadEditors(); ConfigureAnalysis();
            return RunAsync(() => client.SetInputs(settings.Pins[0].Edge, settings.Pins[1].Edge), true);
        }
        private Task ConfigureTdcAsync() { ReadEditors(); ConfigureAnalysis(); measurements.Clear(); tdcTrace.Clear(); return Task.FromResult(0); }
        private void ConfigureAnalysis() { if (analysis != null) analysis.SetTdc(settings.TdcEnabled, settings.StartBlock, settings.CableCorrectionNanoseconds); }
        private Task ResetAsync()
        {
            if (analysis != null) analysis.ResetStatistics(); skippedPolls = 0; timestamps.Clear(); measurements.Clear(); tdcTrace.Clear();
            foreach (PinEditor p in pins) p.Trace.Clear(); Log("Statistics and displayed history reset; capture counters are unchanged."); return Task.FromResult(0);
        }
        private Task ApplyClockAsync()
        {
            if (client == null) throw new InvalidOperationException("Connect TGPIO first.");
            TgpioClockMode mode = (TgpioClockMode)clockMode.SelectedIndex;
            decimal offset = Number(clockOffset), trim = Number(rateTrim);
            return RunAsync(() => {
                TgpioSnapshot now = client.Read();
                clock.Select(mode, now.CrossTimestamp, client.Information.TscNumerator, client.Information.TscDenominator);
                if (clock.Mode == TgpioClockMode.Adjustable) clock.Adjust(now.CrossTimestamp.ArtCycles, offset, trim);
            }, false);
        }
        private Task ProposeCalibrationAsync(uint output)
        {
            if (analysis == null || latest == null || latest.Blocks[output].Direction != TgpioDirection.Output ||
                latest.Blocks[1 - output].Direction != TgpioDirection.Input) throw new InvalidOperationException("Run one output into the other pin as a rising-edge input first.");
            ReadEditors();
            TgpioPinSettings applied = appliedPins[output];
            if (applied == null || applied.Direction != TgpioDirection.Output || clock.Mode != TgpioClockMode.RawArt || !applied.AlignUtc ||
                applied.PeriodNanoseconds != 1000000000m || (latest.Blocks[1 - output].Control & 12u) != 0)
                throw new InvalidOperationException("This calibration requires a 1 Hz output on the raw ART grid and a rising-edge input.");
            TgpioStatistics phase = analysis.Phases(1 - output);
            if (phase.Count < 8 || analysis.Overwritten(1 - output) != 0) throw new InvalidOperationException("Collect at least eight captures without overwritten events before proposing a correction.");
            if (phase.Maximum - phase.Minimum > 100000m) throw new InvalidOperationException("The loopback phase is not stable enough for calibration. Inspect the signal and polarity first.");
            decimal proposed = applied.PhaseNanoseconds - phase.Mean;
            pins[output].Phase.Text = proposed.ToString("0.###", CultureInfo.InvariantCulture);
            status.Text = string.Format(CultureInfo.InvariantCulture, "Proposed pin {0} phase offset: {1:0.###} ns from {2} loopback samples. Select Apply pin to use it.", output, proposed, phase.Count);
            Log(status.Text); return Task.FromResult(0);
        }
        private void ReadEditors(bool includePair = false)
        {
            var value = new TgpioSettings { PollMilliseconds = checked((int)Number(poll)), HistoryLimit = checked((int)Number(history)),
                ExpectedInputPeriodNanoseconds = Number(expected), CableCorrectionNanoseconds = Number(cable), TdcEnabled = tdc.IsChecked == true,
                StartBlock = checked((uint)startPin.SelectedIndex), StopOnDisconnect = retain.IsChecked != true,
                ClockMode = (TgpioClockMode)clockMode.SelectedIndex, ClockOffsetNanoseconds = Number(clockOffset), RateTrimPartsPerBillion = Number(rateTrim) };
            for (int i = 0; i < 2; i++) value.Pins[i] = new TgpioPinSettings {
                Direction = (TgpioDirection)pins[i].Direction.SelectedIndex, Edge = (TgpioEdge)pins[i].Edge.SelectedIndex,
                PeriodNanoseconds = Number(pins[i].Period), DutyPercent = Number(pins[i].Duty), PhaseNanoseconds = Number(pins[i].Phase),
                StartDelayNanoseconds = Number(pins[i].Delay), PulseNanoseconds = Number(pins[i].Width), AlignUtc = pins[i].Align.IsChecked == true };
            value.PairPeriodNanoseconds = includePair ? Number(pairPeriod) : settings.PairPeriodNanoseconds;
            value.PairPhaseDegrees = includePair ? Number(pairPhase) : settings.PairPhaseDegrees;
            TgpioSettingsStore.Validate(value); settings = value;
        }
        private void LoadEditors()
        {
            for (int i = 0; i < 2; i++)
            {
                TgpioPinSettings p = settings.Pins[i]; pins[i].Direction.SelectedIndex = (int)p.Direction; pins[i].Edge.SelectedIndex = (int)p.Edge;
                pins[i].Period.Text = Format(p.PeriodNanoseconds); pins[i].Duty.Text = Format(p.DutyPercent); pins[i].Phase.Text = Format(p.PhaseNanoseconds);
                pins[i].Delay.Text = Format(p.StartDelayNanoseconds); pins[i].Width.Text = Format(p.PulseNanoseconds); pins[i].Align.IsChecked = p.AlignUtc;
            }
            pairPeriod.Text = Format(settings.PairPeriodNanoseconds); pairPhase.Text = Format(settings.PairPhaseDegrees);
            poll.Text = Format(settings.PollMilliseconds); history.Text = Format(settings.HistoryLimit); expected.Text = Format(settings.ExpectedInputPeriodNanoseconds);
            clockMode.SelectedIndex = (int)settings.ClockMode; clockOffset.Text = Format(settings.ClockOffsetNanoseconds); rateTrim.Text = Format(settings.RateTrimPartsPerBillion);
            cable.Text = Format(settings.CableCorrectionNanoseconds); tdc.IsChecked = settings.TdcEnabled; startPin.SelectedIndex = (int)settings.StartBlock; retain.IsChecked = !settings.StopOnDisconnect;
        }
        private static string Format(decimal value) { return value.ToString(CultureInfo.InvariantCulture); }
        private static decimal Number(TextBox entry)
        {
            decimal value;
            if (!decimal.TryParse(entry.Text, NumberStyles.AllowLeadingSign | NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out value))
                throw new InvalidDataException(AutomationProperties.GetName(entry) + " must be a number using a decimal point.");
            return value;
        }
        private Task SaveAsync()
        {
            ReadEditors(true); ConfigureAnalysis(); timer.Interval = TimeSpan.FromMilliseconds(settings.PollMilliseconds);
            TgpioSettingsStore.Save(TgpioSettingsStore.DefaultPath, settings); Log("Settings saved. No pin was armed by saving."); return Task.FromResult(0);
        }
        private Task ExportSettingsAsync()
        {
            ReadEditors(true); var dialog = new SaveFileDialog { Filter = "TGPIO settings (*.json)|*.json", FileName = "TGPIO-settings.json" };
            if (dialog.ShowDialog() == true) TgpioSettingsStore.Save(dialog.FileName, settings); return Task.FromResult(0);
        }
        private Task ImportSettingsAsync()
        {
            var dialog = new OpenFileDialog { Filter = "TGPIO settings (*.json)|*.json" };
            if (dialog.ShowDialog() == true) { settings = TgpioSettingsStore.Load(dialog.FileName); LoadEditors(); Log("Settings imported for review. Apply pins explicitly to change hardware."); }
            return Task.FromResult(0);
        }
        private Task ExportTimestampsAsync()
        {
            var text = new StringBuilder("sequence,observed_utc,block,event_counter,art_ticks,counter_delta,overwritten,interval_ns,observed_span_ns,art_second_phase_ns\r\n");
            foreach (TgpioTimestampRecord r in timestamps) text.AppendFormat(CultureInfo.InvariantCulture, "{0},{1:O},{2},{3},{4},{5},{6},{7},{8},{9}\r\n",
                r.Sequence, r.ObservedUtc, r.Block, r.Counter, r.ArtTicks, r.CounterDelta, r.OverwrittenEvents, r.IntervalNanoseconds, r.ObservedSpanNanoseconds, r.PhaseNanoseconds);
            return ExportAsync("TGPIO-timestamps.csv", "CSV (*.csv)|*.csv", text.ToString());
        }
        private Task ExportTdcAsync()
        {
            var text = new StringBuilder("sequence,observed_utc,start_block,start_art_ticks,stop_art_ticks,signed_ticks,raw_ns,corrected_ns,overwritten\r\n");
            foreach (TgpioTdcRecord r in measurements) text.AppendFormat(CultureInfo.InvariantCulture, "{0},{1:O},{2},{3},{4},{5},{6},{7},{8}\r\n",
                r.Sequence, r.ObservedUtc, r.StartBlock, r.StartArtTicks, r.StopArtTicks, r.SignedTicks, r.RawNanoseconds, r.CorrectedNanoseconds, r.OverwrittenEvents);
            return ExportAsync("TGPIO-TDC.csv", "CSV (*.csv)|*.csv", text.ToString());
        }
        private Task ExportJournalAsync() { return ExportAsync("TGPIO-activity.txt", "Text (*.txt)|*.txt", string.Join(Environment.NewLine, journal)); }
        private Task ExportAsync(string name, string filter, string text)
        {
            var dialog = new SaveFileDialog { FileName = name, Filter = filter };
            if (dialog.ShowDialog() == true) File.WriteAllText(dialog.FileName, text, new UTF8Encoding(true)); return Task.FromResult(0);
        }
        private void AddBounded<T>(ObservableCollection<T> collection, T value)
        { collection.Add(value); while (collection.Count > settings.HistoryLimit) collection.RemoveAt(0); }
        private void Log(string message) { journal.Insert(0, DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture) + " " + message); while (journal.Count > 1000) journal.RemoveAt(journal.Count - 1); }
        private void Failure(Exception ex) { status.Text = ex.Message; Log("Operation failed: " + ex.Message); }
        public void Dispose()
        {
            if (disposed) return; disposed = true; timer.Stop(); polling = false;
            // Dispose uses an unannounced close, which retires this session's pins.
            // Retention requires the explicit Disconnect action above.
            TgpioClient current = client; client = null;
            if (current != null) Task.Run(() => { io.Wait(); try { current.Dispose(); } finally { io.Release(); } });
        }
    }
}
