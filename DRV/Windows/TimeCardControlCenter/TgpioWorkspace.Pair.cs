using System;
using System.Globalization;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace TimeCardControlCenter
{
    public sealed partial class TgpioWorkspace
    {
        private readonly TextBox pairPeriod = Entry("Paired period in nanoseconds", "1000000");
        private readonly TextBox pairPhase = Entry("TGPIO 1 delay in degrees", "0");
        private readonly TextBlock pairPreview = Text(""), pairState = Text("");
        private readonly PairTrace pairTrace = new PairTrace { Height = 90 };
        private Button startPair, stopPair;
        private bool pairing, pairValid;
        private readonly TextBlock livePins = Text("");

        private UIElement BuildPair()
        {
            var panel = new StackPanel();
            panel.Children.Add(Text("Paired square waves", 20));
            panel.Children.Add(Text("Two 50% duty outputs on the raw ART clock. TGPIO 0 sets the reference edge one second ahead. These settings are independent of Pin controls."));
            var fields = new WrapPanel();
            var period = new StackPanel { Width = 190, Margin = new Thickness(0, 0, 16, 0) };
            var delay = new StackPanel { Width = 190 };
            Field(period, "Shared period (ns)", pairPeriod);
            Field(delay, "TGPIO 1 delay (degrees)", pairPhase);
            fields.Children.Add(period); fields.Children.Add(delay); panel.Children.Add(fields);
            var presets = new WrapPanel();
            foreach (string angle in new[] { "0", "90", "180", "270" })
                presets.Children.Add(Action(angle + "°", () => { pairPhase.Text = angle; return Task.FromResult(0); }));
            panel.Children.Add(presets);
            panel.Children.Add(Text("Preview   /   TGPIO 0 above, TGPIO 1 below"));
            panel.Children.Add(pairTrace);
            panel.Children.Add(pairPreview);
            panel.Children.Add(Text("90° and 270° separate every edge by a quarter cycle. At 180° the pins switch together in opposite directions."));
            var actions = new WrapPanel { Margin = new Thickness(0, 10, 0, 0) };
            startPair = Action("Start both outputs", StartPairAsync);
            stopPair = Action("Stop both outputs", () => RunAsync(() => client.StopAll(), true));
            actions.Children.Add(startPair); actions.Children.Add(stopPair);
            panel.Children.Add(actions); panel.Children.Add(livePins); panel.Children.Add(pairState);
            pairPeriod.TextChanged += (s, e) => UpdatePair();
            pairPhase.TextChanged += (s, e) => UpdatePair();
            return panel;
        }

        private bool PairReady()
        {
            return client != null && client.Information.BlockCount == 2 &&
                (client.Access & BrokerAccess.Configure) != 0 && Has(TgpioFeatures.PeriodicOutput);
        }

        private void UpdatePairState()
        {
            bool ready = PairReady() && latest != null;
            var a = ready ? latest.Blocks[0] : null;
            var b = ready ? latest.Blocks[1] : null;
            bool idle = ready && a.Direction == TgpioDirection.Off && b.Direction == TgpioDirection.Off;
            bool low = idle && !a.TrackedHigh && !b.TrackedHigh;
            startPair.IsEnabled = pairValid && low && !pairing;
            stopPair.IsEnabled = ready && (a.Direction == TgpioDirection.Output || b.Direction == TgpioDirection.Output)
                && a.Direction != TgpioDirection.Input && b.Direction != TgpioDirection.Input;
            livePins.Text = !ready ? "" : idle ? (low ? "Both pins are off" : "A pin is latched high. Paired start is blocked.") :
                "TGPIO 0  " + a.Direction + "     |     TGPIO 1  " + b.Direction;
        }

        private void UpdatePair()
        {
            if (startPair == null) return;
            pairValid = false;
            pairTrace.Visibility = Visibility.Hidden;
            pairState.Text = client == null ? "Connect TGPIO to check the hardware resolution." :
                !PairReady() ? "Requires two output-capable blocks and configuration access." :
                "Start only with both pins connected to passive inputs. Stop both before changing phase.";
            try
            {
                decimal period = Number(pairPeriod), angle = Number(pairPhase);
                TgpioPair.Validate(period, angle);
                if (client == null)
                    pairPreview.Text = string.Format(CultureInfo.InvariantCulture, "Requested delay {0:0.###} ns", period * angle / 360);
                else
                {
                    var pair = new TgpioPair(client.Information.ArtFrequencyHz, period, angle);
                    pairPreview.Text = Describe(pair);
                    angle = pair.Degrees;
                    pairValid = true;
                }
                pairTrace.Show((double)angle / 360);
                pairTrace.Visibility = Visibility.Visible;
            }
            catch (Exception ex) { pairPreview.Text = ex.Message; }
            UpdatePairState();
        }

        private static string Describe(TgpioPair pair)
        {
            return string.Format(CultureInfo.InvariantCulture,
                "{0:0.######} Hz  |  {1:0.###} ns period  |  TGPIO 1 +{2:0.###} ns ({3} ticks, {4:0.######}°)",
                1000000000m / pair.PeriodNs, pair.PeriodNs, pair.OffsetNs, pair.OffsetTicks, pair.Degrees);
        }

        private async Task StartPairAsync()
        {
            if (!PairReady() || pairing) throw new InvalidOperationException("Connect two writable TGPIO outputs first.");
            var session = client;
            var pair = new TgpioPair(session.Information.ArtFrequencyHz, Number(pairPeriod), Number(pairPhase));
            pairing = true;
            startPair.IsEnabled = false;
            try
            {
                await RunAsync(() => pair.Arm(session.Read, session.StartOutput, session.StopAll), true);
                appliedPins[0] = appliedPins[1] = null;
                status.Text = "Paired outputs armed  |  " + Describe(pair);
                Log(status.Text);
            }
            finally { pairing = false; UpdatePair(); }
        }

        private sealed class PairTrace : FrameworkElement
        {
            private double delay;
            internal void Show(double cycles) { delay = cycles; InvalidateVisual(); }

            protected override void OnRender(DrawingContext dc)
            {
                double cycle = Math.Max(0, ActualWidth - 8) / 2.2;
                if (cycle == 0) return;
                var grid = new Pen(TryFindResource("BorderBrush") as Brush ?? Brushes.DimGray, 1);
                for (int i = 0; i <= 8; i++)
                {
                    double x = 4 + cycle * (0.1 + i / 4.0);
                    dc.DrawLine(grid, new Point(x, 0), new Point(x, ActualHeight));
                }
                for (int i = 0; i < 2; i++)
                {
                    var pen = new Pen(TryFindResource(i == 0 ? "AccentBrush" : "CyanBrush") as Brush ?? Brushes.SteelBlue, 2);
                    double y = 34 + i * 44;
                    var last = new Point(4, y);
                    for (double edge = 0.1 + i * delay; edge < 2.2; edge += 0.5)
                    {
                        var corner = new Point(4 + cycle * edge, last.Y);
                        dc.DrawLine(pen, last, corner);
                        last = new Point(corner.X, last.Y == y ? y - 24 : y);
                        dc.DrawLine(pen, corner, last);
                    }
                    dc.DrawLine(pen, last, new Point(ActualWidth - 4, last.Y));
                }
            }
        }
    }
}
