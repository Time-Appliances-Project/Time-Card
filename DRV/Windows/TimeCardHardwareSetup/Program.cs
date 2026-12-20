using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Threading.Tasks;
using System.Windows.Forms;
[assembly: AssemblyTitle("Time Card Hardware Setup")]
[assembly: AssemblyCompany("Ahmad Byagowi")]
[assembly: AssemblyProduct("Time Card Hardware Setup")]
[assembly: AssemblyCopyright("Copyright Ahmad Byagowi and Time Card contributors")]
[assembly: AssemblyVersion("1.56.0.0")]
[assembly: AssemblyFileVersion("1.56.0.0")]
namespace TimeCardHardwareSetup
{
    internal sealed class SetupWindow : Form
    {
        private readonly TextBox account = new TextBox();
        private readonly ComboBox cardAccess = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList };
        private readonly ComboBox pinAccess = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList };
        private readonly CheckBox installTgpio = new CheckBox();
        private readonly TextBox log = new TextBox { Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical };
        private readonly Button install = new Button { Text = "Install", BackColor = Color.FromArgb(0, 95, 165), ForeColor = Color.White, FlatStyle = FlatStyle.Flat };
        private readonly Button remove = new Button { Text = "Remove broker" };
        private readonly Label status = new Label { AutoEllipsis = true };
        private readonly HardwarePlan plan;
        private bool busy;

        private void Place(Control control, int x, int y, int width, int height)
        {
            control.SetBounds(x, y, width, height);
            Controls.Add(control);
        }

        internal SetupWindow(bool uninstall)
        {
            Text = "Time Card Hardware Setup 1.56";
            AutoScaleDimensions = new SizeF(96, 96);
            AutoScaleMode = AutoScaleMode.Dpi;
            Font = new Font("Segoe UI", 9.5f);
            BackColor = Color.White;
            ForeColor = Color.FromArgb(25, 45, 65);
            ClientSize = new Size(576, 544);
            AutoScroll = true;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            plan = uninstall ? new HardwarePlan("", "", "") : HardwarePlan.Detect();
            SuspendLayout();
            Place(new Label { Text = "Set up local hardware", Font = new Font(Font.FontFamily, 16, FontStyle.Bold) }, 22, 14, 530, 36);
            Place(new Label { Text = "PCIe Time Cards   " + plan.Cards, AutoEllipsis = true }, 26, 54, 524, 24);
            installTgpio.Text = plan.Profile == null ? "No supported TGPIO board detected. Keep the current driver."
                : "Install or repair TGPIO on " + plan.DisplayName;
            installTgpio.Checked = installTgpio.Enabled = plan.Profile != null;
            Place(installTgpio, 26, 80, 524, 26);
            Place(new Label { Text = "Windows account for Time Card Studio" }, 26, 124, 524, 22);
            account.Text = plan.Account;
            Place(account, 26, 149, 524, 28);
            Place(new Label { Text = "Time Card access" }, 26, 188, 252, 22);
            Place(new Label { Text = "TGPIO pin access" }, 296, 188, 254, 22);
            cardAccess.Items.AddRange(new object[] { "Keep existing permissions", "Read only", "Configuration", "Configuration and maintenance" });
            pinAccess.Items.AddRange(new object[] { "Keep existing permissions", "Read only", "Configuration" });
            cardAccess.SelectedIndex = pinAccess.SelectedIndex = 0;
            Place(cardAccess, 26, 212, 254, 28);
            Place(pinAccess, 296, 212, 254, 28);
            Place(new Label { Text = "New users can monitor by default. Configuration permissions apply to the Store app. Maintenance allows firmware, EEPROM and Windows clock changes." }, 26, 251, 524, 58);
            Place(install, 26, 313, 146, 37);
            Place(remove, 405, 313, 145, 37);
            string initial = "Ready to install the hardware broker and signed drivers.";
#if QUALIFICATION
            initial = "LAB QUALIFICATION BUILD. Setup and broker are unsigned.";
#endif
            status.Text = initial;
            Place(status, 26, 367, 524, 25);
            Place(log, 26, 397, 524, 122);
            log.Text = "No account permissions change unless you choose an access level.\r\nLeave the TGPIO panel open in Studio for automatic connection.";
            ResumeLayout(true);
            install.Click += async (sender, e) => await Execute(false);
            remove.Click += async (sender, e) => {
                if (MessageBox.Show(this, "Remove the hardware broker and its permissions? Drivers remain installed.", Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) == DialogResult.Yes)
                    await Execute(true);
            };
            FormClosing += (sender, e) => { if (busy) e.Cancel = true; };
            if (uninstall) Shown += async (sender, e) => await Execute(true);
        }

        private async Task Execute(bool uninstall)
        {
            if (busy) return;
            try
            {
                int cards = uninstall ? 0 : cardAccess.SelectedIndex;
                int pins = uninstall ? 0 : pinAccess.SelectedIndex;
                string sid = null;
                if (cards != 0 || pins != 0)
                {
                    sid = HardwarePlan.ResolveUser(account.Text);
                    string prompt = "Apply these permissions to " + account.Text.Trim() + "?\r\n\r\nTime Card: " +
                        cardAccess.Text + "\r\nTGPIO pins: " + pinAccess.Text;
                    if (MessageBox.Show(this, prompt, Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question,
                        MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
                }
                string profile = !uninstall && installTgpio.Checked ? plan.Profile : null;
                busy = true;
                install.Enabled = remove.Enabled = account.Enabled = cardAccess.Enabled = pinAccess.Enabled = installTgpio.Enabled = false;
                status.Text = uninstall ? "Removing the hardware broker..." : "Checking and installing hardware components...";
                log.Clear();
                string result = await Task.Run(() => RunSetup(uninstall, sid, cards, pins, profile));
                log.Text = result;
                status.Text = uninstall ? "Broker removed." : result.Contains("Restart required: True")
                    ? "Installation complete. Restart Windows to finish."
                    : "Setup complete. Return to Time Card Studio.";
                cardAccess.SelectedIndex = pinAccess.SelectedIndex = 0;
                install.Text = "Install / repair";
            }
            catch (Exception ex)
            {
                status.Text = "Setup did not finish. See details below.";
                log.Text = ex.Message;
                MessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            finally
            {
                busy = false;
                install.Enabled = remove.Enabled = account.Enabled = cardAccess.Enabled = pinAccess.Enabled = true;
                installTgpio.Enabled = plan.Profile != null;
            }
        }

        private static string RunSetup(bool uninstall, string sid, int cards, int pins, string profile)
        {
            if (profile != null && profile != "W890" && profile != "Z890" &&
                profile != "FE00Dual" && profile != "FE00Single") throw new ArgumentException("Unknown motherboard.");
            if (cards < 0 || cards > 3 || pins < 0 || pins > 2 || (sid == null) != (cards == 0 && pins == 0))
                throw new ArgumentException("Invalid access selection.");
            if (sid != null && new SecurityIdentifier(sid).Value != sid) throw new ArgumentException("Invalid account.");
            string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Time Card", "Hardware Setup", Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            var acl = new DirectorySecurity(); acl.SetAccessRuleProtection(true, false);
            foreach (string authority in new[] { "S-1-5-18", "S-1-5-32-544" })
                acl.AddAccessRule(new FileSystemAccessRule(new SecurityIdentifier(authority), FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
            Directory.SetAccessControl(root, acl);
            try
            {
                using (Stream resource = Assembly.GetExecutingAssembly().GetManifestResourceStream("TimeCardHardwareSetup.Payload"))
                using (var archive = new ZipArchive(resource, ZipArchiveMode.Read))
                    foreach (ZipArchiveEntry entry in archive.Entries)
                    {
                        string path = Path.GetFullPath(Path.Combine(root, entry.FullName));
                        if (!path.StartsWith(root + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("Invalid setup payload path");
                        // Compress-Archive can include explicit directories. File entries create their parents below.
                        if (entry.FullName.EndsWith("/", StringComparison.Ordinal) || entry.FullName.EndsWith("\\", StringComparison.Ordinal))
                        {
                            if (entry.Length != 0) throw new InvalidDataException("Unexpected data in setup directory entry");
                            continue;
                        }
                        Directory.CreateDirectory(Path.GetDirectoryName(path));
                        using (Stream source = entry.Open()) using (var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write)) source.CopyTo(output);
                    }
                File.Copy(Assembly.GetExecutingAssembly().Location, Path.Combine(root, "TimeCardHardwareSetup.exe"));
                string script = Path.Combine(root, "install-hardware-broker.ps1");
                var process = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "WindowsPowerShell", "v1.0", "powershell.exe")) {
                    UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true,
                    Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + script + "\" -PayloadDirectory \"" + root + "\"" +
                        (uninstall ? " -Uninstall" : (sid == null ? "" : " -OperatorSid " + sid) + " -CardAccess " + cards + " -PinAccess " + pins + (profile == null ? "" : " -TgpioProfile " + profile))
#if QUALIFICATION
                        + " -Qualification"
#endif
                };
                using (Process child = Process.Start(process))
                {
                    Task<string> output = child.StandardOutput.ReadToEndAsync(); Task<string> error = child.StandardError.ReadToEndAsync();
                    child.WaitForExit(); string text = output.GetAwaiter().GetResult() + error.GetAwaiter().GetResult();
                    if (child.ExitCode != 0 && child.ExitCode != 3010) throw new InvalidOperationException("Setup failed (" + child.ExitCode + ").\r\n" + text);
                    return text;
                }
            }
            finally { Directory.Delete(root, true); }
        }
        // The Studio action only enables monitoring. Never accept a board,
        // account, path or permission grant from an unelevated caller.
        [STAThread] private static int Main(string[] args)
        {
            if (args.Length == 1 && string.Equals(args[0], "/studio", StringComparison.OrdinalIgnoreCase))
            {
                try
                {
                    string profile = HardwarePlan.Detect().Profile;
                    if (profile == null) return 50;
                    string result = RunSetup(false, null, 0, 0, profile);
                    return result.Contains("Restart required: True") ? 3010 : 0;
                }
                catch (Exception ex)
                {
                    if (ex.Message.Contains("Stop active TGPIO pins") || ex.Message.Contains("Close active timing applications")) return 170;
                    return 1603;
                }
            }
            if (args.Length > 1 || (args.Length == 1 && !string.Equals(args[0], "/uninstall", StringComparison.OrdinalIgnoreCase)))
                return 87;
            Application.EnableVisualStyles();
            Application.Run(new SetupWindow(args.Length == 1));
            return 0;
        }
    }
}
