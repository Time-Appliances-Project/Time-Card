// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Diagnostics;
using System.Globalization;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;

namespace TimeCardControlCenter
{
    public partial class MainWindow
    {
        private CancellationTokenSource discipline;
        private WindowsClockSlew windowsSlew;

        private bool DisciplineBusy()
        {
            if (discipline == null) return false;
            DisciplineStatus.Text = "Stop continuous discipline before changing either clock or its source.";
            return true;
        }

        private void StopDiscipline(string message = "Stopped")
        {
            if (discipline == null) return;
            discipline.Cancel();
            discipline = null;
            try { if (windowsSlew != null) windowsSlew.Dispose(); }
            catch (Exception ex) { message += " · Check Windows clock restoration. " + ex.Message; }
            windowsSlew = null;
            DisciplineStatus.Text = message;
            DisciplineOptions.IsEnabled = true;
            DisciplineStart.Content = "Start";
            Log("Clock discipline · " + message);
        }

        private async void Discipline_Click(object sender, RoutedEventArgs e)
        {
            if (discipline != null) { StopDiscipline(); return; }
            TimeCardClient card;
            int generation, bias;
            if (!TryCaptureDeviceSession(out card, out generation))
            {
                DisciplineStatus.Text = "Connect a local Time Card to start.";
                return;
            }
            if (!int.TryParse(DisciplineOffset.Text, out bias) || Math.Abs((long)bias) > 100)
            {
                DisciplineStatus.Text = "Enter whole seconds from -100 to 100 for card time minus UTC.";
                return;
            }
            var target = (DisciplineTarget)DisciplineMode.SelectedIndex;
            bool strict = DisciplinePath.SelectedIndex == 1;
            int interval = new[] { 1000, 500, 250 }[DisciplineRate.SelectedIndex];
            if (target == DisciplineTarget.Windows &&
                MessageBox.Show(this, "Continuously slew this PC’s UTC clock from the selected card?\n\n" +
                    "Confirm card time minus UTC is " + bias + " seconds and no other software is steering Windows. " +
                    "Studio limits the correction to 100 ppm and never steps time.",
                    "Confirm Windows clock discipline", MessageBoxButton.YesNo, MessageBoxImage.Warning,
                    MessageBoxResult.No) != MessageBoxResult.Yes) return;

            using (var run = new CancellationTokenSource())
            {
                discipline = run;
                DisciplineOptions.IsEnabled = false;
                DisciplineStart.Content = "Stop";
                DisciplineStatus.Text = "Checking clock source…";
                DisciplinePhase.Clear();
                DisciplineFrequency.Clear();
                var servo = new ClockServo(target, bias);
                int count = 0;
                try
                {
                    if (target == DisciplineTarget.Windows) windowsSlew = new WindowsClockSlew();
                    while (!run.IsCancellationRequested)
                    {
                        var sample = await Task.Run(() => ClockSampler.Read(card, strict));
                        if (run.IsCancellationRequested) return;
                        if (!IsDeviceSessionCurrent(card, generation))
                            throw new InvalidOperationException("Device changed.");
                        servo.Update(sample, Stopwatch.GetTimestamp());
                        if (windowsSlew != null) windowsSlew.Apply(servo.Ppm);
                        DisciplinePhase.AddSample(servo.ErrorNs / 1000.0);
                        DisciplineFrequency.AddSample(servo.Ppm);
                        DisciplineStatus.Text = string.Format(CultureInfo.CurrentCulture,
                            "{0} · {1} · {2:N0} samples · window {3:N0} ns\nPhase {4:N3} µs    Correction {5:+0.000;-0.000;0} ppm",
                            sample.Path, sample.Locked ? "PHC locked" : "PHC unlocked", ++count,
                            sample.WidthNs, servo.ErrorNs / 1000.0, servo.Ppm);
                        await Task.Delay(interval, run.Token);
                    }
                }
                catch (OperationCanceledException) when (run.IsCancellationRequested) { }
                catch (Exception ex)
                {
                    if (discipline == run) StopDiscipline("Stopped · " + ex.Message);
                }
                finally { if (discipline == run) StopDiscipline(); }
            }
        }
    }
}
