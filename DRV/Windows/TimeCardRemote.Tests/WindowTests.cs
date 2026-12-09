// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using System.Threading.Tasks;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using TimeCardRemote;
internal sealed class RemoteWindowTests
{
    private sealed class Fixture : IRemoteTransport
    {
        internal string Platform;
        internal bool FailRead, FailApply, Closed, Missing, Multiple;
        internal int Writes, Cancels;
        public Dictionary<string, object> Request(Dictionary<string, object> request)
        {
            string op = Json.Text(request, "op");
            if (op == "snapshot")
            {
                if (FailRead) throw new IOException("fixture transport failure");
                if (Missing) return Json.Object("connected", false, "cards", new[] { Json.Object("id", "43", "name", "another card") });
                if (Multiple)
                {
                    var inventory = new[] { Json.Object("id", "42", "name", "first card"), Json.Object("id", "43", "name", "second card") };
                    string selected = Json.Text(request, "service");
                    if (selected == null) return Json.Object("connected", false, "cards", inventory);
                    return Json.Object("connected", true, "cards", inventory, "service", selected, "platform", Platform,
                        "board", selected, "phc_seconds", selected == "42" ? "1796799999" : "1796800000", "phc_nanoseconds", 123456789, "actions", new string[0]);
                }
                return Json.Object("connected", true, "cards", new[] { Json.Object("id", "42", "name", "fixture") },
                    "service", "42", "platform", Platform, "board", "fixture", "phc_seconds", "1796799999", "phc_nanoseconds", 123456789,
                    "actions", new[] { "source" }, "clock", Json.Object("name", "PPS"));
            }
            if (op == "prepare") return Json.Object("review", Json.Object("service", "42", "token", "fixture-token", "expires_seconds", 120, "summary", "Fixture source review", "detail", "No hardware is used"));
            if (op == "apply") { Writes++; if (FailApply) throw new IOException("Unknown outcome fixture"); return Json.Object("done", true); }
            Cancels++; return Json.Object("cancelled", true);
        }
        public void Dispose() { Closed = true; }
    }
    private static void Check(bool value, string message) { if (!value) throw new Exception(message); }
    private static T Field<T>(object window, string name) { return (T)window.GetType().GetField(name, BindingFlags.NonPublic | BindingFlags.Instance).GetValue(window); }
    private static void Run(object window, string method)
    {
        var task = (Task)window.GetType().GetMethod(method, BindingFlags.NonPublic | BindingFlags.Instance).Invoke(window, null);
        var frame = new DispatcherFrame(); var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(10) }; var deadline = DateTime.UtcNow.AddSeconds(5);
        timer.Tick += (s, e) => { if (task.IsCompleted && !Field<bool>(window, "busy") || DateTime.UtcNow > deadline) frame.Continue = false; };
        timer.Start(); if (!task.IsCompleted || Field<bool>(window, "busy")) Dispatcher.PushFrame(frame); timer.Stop();
        Check(task.IsCompleted && !Field<bool>(window, "busy"), "UI operation timed out"); task.GetAwaiter().GetResult();
    }
    [STAThread]
    private static int Main()
    {
        try
        {
            SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext(Dispatcher.CurrentDispatcher));
            var type = typeof(IRemoteTransport).Assembly.GetType("TimeCardControlCenter.RemoteWindow", true);
            foreach (string platform in new[] { "windows", "macos", "linux" })
            {
                var fixture = new Fixture { Platform = platform };
                Func<string, string, bool, IRemoteTransport> factory = (host, helper, control) => fixture;
                var window = (Window)Activator.CreateInstance(type, BindingFlags.Instance | BindingFlags.NonPublic, null, new object[] { factory }, null);
                window.Show(); Field<TextBox>(window, "host").Text = "fixture@host";
                Run(window, "Connect");
                Check(Field<TextBlock>(window, "clock").Text.Contains("1796799999.123456789"), "UI lost raw PHC precision");
                Check(!Field<Button>(window, "prepare").IsEnabled, "Read-only mode allowed a write");
                fixture.FailRead = true; Run(window, "Refresh");
                Check(Field<TextBlock>(window, "clock").Text == "No live remote data", "Disconnected values remained live");
                Check(fixture.Closed, "Disconnected transport was retained"); window.Close();
            }
            var changing = new Fixture { Platform = "windows", FailApply = true };
            Func<string, string, bool, IRemoteTransport> controlFactory = (host, helper, control) => { Check(control, "Control mode not explicit"); return changing; };
            var edit = (Window)Activator.CreateInstance(type, BindingFlags.Instance | BindingFlags.NonPublic, null, new object[] { controlFactory }, null);
            edit.Show(); Field<TextBox>(edit, "host").Text = "fixture@host"; Field<CheckBox>(edit, "control").IsChecked = true; Run(edit, "Connect");
            Field<ComboBox>(edit, "action").SelectedItem = "source"; Field<TextBox>(edit, "args").Text = "3"; Run(edit, "Prepare");
            Check(changing.Writes == 0, "UI preparation wrote hardware");
            Field<TextBox>(edit, "confirm").Text = "apply"; Check(!Field<Button>(edit, "apply").IsEnabled, "Inexact confirmation accepted");
            Field<TextBox>(edit, "confirm").Text = "APPLY"; Check(Field<Button>(edit, "apply").IsEnabled, "Exact reviewed confirmation unavailable");
            Run(edit, "CancelReview");
            Check(changing.Cancels == 1 && changing.Writes == 0 && !Field<Button>(edit, "apply").IsEnabled, "Cancel applied or retained a review");
            Check(Field<TextBlock>(edit, "clock").Text.Contains("1796799999.123456789"), "Cancel did not resume monitoring");
            Run(edit, "Prepare");
            edit.GetType().GetField("deadline", BindingFlags.NonPublic | BindingFlags.Instance).SetValue(edit, 0L);
            Field<TextBox>(edit, "confirm").Text = "APPLY";
            Check(!Field<Button>(edit, "apply").IsEnabled, "Expired confirmation accepted");
            Run(edit, "CancelReview"); Run(edit, "Prepare"); Field<TextBox>(edit, "confirm").Text = "APPLY";
            Run(edit, "Apply"); Check(changing.Writes == 1 && changing.Closed, "Uncertain write retried or retained connection");
            Check(Field<TextBlock>(edit, "status").Text.Contains("unknown"), "Missing uncertain-outcome warning"); edit.Close();
            var missing = new Fixture { Platform = "windows" };
            Func<string, string, bool, IRemoteTransport> missingFactory = (host, helper, control) => missing;
            var removed = (Window)Activator.CreateInstance(type, BindingFlags.Instance | BindingFlags.NonPublic, null, new object[] { missingFactory }, null);
            removed.Show(); Field<CheckBox>(removed, "control").IsChecked = true; Run(removed, "Connect");
            Field<ComboBox>(removed, "action").SelectedItem = "source"; Check(Field<Button>(removed, "prepare").IsEnabled, "Live card review unavailable");
            missing.Missing = true; Run(removed, "Refresh");
            Check(!Field<Button>(removed, "prepare").IsEnabled && !Field<TextBlock>(removed, "clock").Text.Contains("1796799999"), "Removed card retained live controls"); removed.Close();
            var twoCards = new Fixture { Platform = "windows", Multiple = true };
            Func<string, string, bool, IRemoteTransport> twoFactory = (host, helper, control) => twoCards;
            var multi = (Window)Activator.CreateInstance(type, BindingFlags.Instance | BindingFlags.NonPublic, null, new object[] { twoFactory }, null);
            multi.Show(); Run(multi, "Connect");
            var picker = Field<ComboBox>(multi, "cards"); var inventoryBefore = picker.ItemsSource;
            Check(picker.Items.Count == 2 && picker.SelectedIndex == -1, "Multiple cards were selected implicitly");
            Run(multi, "Refresh"); Check(object.ReferenceEquals(inventoryBefore, picker.ItemsSource), "Polling replaced an unchanged card inventory");
            picker.SelectedIndex = 1; Run(multi, "Refresh");
            Check(Field<string>(multi, "selected") == "43" && Field<TextBlock>(multi, "clock").Text.Contains("1796800000.123456789"), "Explicit second-card selection was lost");
            Run(multi, "Refresh"); Check(picker.SelectedIndex == 1, "Polling reset the selected card");
            picker.SelectedIndex = 0; Run(multi, "Refresh");
            Check(Field<string>(multi, "selected") == "42" && Field<TextBlock>(multi, "clock").Text.Contains("1796799999.123456789"), "First-card switching failed"); multi.Close();
            Console.WriteLine("Remote WPF UI checks passed for Windows/macOS/Linux snapshots, read-only access, cancellation, expiry, removed cards, exact confirmation and disconnect/unknown-write handling."); return 0;
        }
        catch (Exception ex) { Console.Error.WriteLine(ex); return 1; }
    }
}
