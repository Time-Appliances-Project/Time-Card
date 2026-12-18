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
[assembly: AssemblyVersion("1.55.0.0")]
[assembly: AssemblyFileVersion("1.55.0.0")]
namespace TimeCardHardwareSetup
{
    internal sealed class SetupWindow : Form
    {
        private readonly TextBox account = new TextBox { Width = 530 };
        private readonly ComboBox permissions = new ComboBox { Width = 530, DropDownStyle = ComboBoxStyle.DropDownList };
        private readonly CheckBox tgpioConfiguration = new CheckBox { Text = "Allow this account to configure TGPIO pins", AutoSize = true };
        private readonly ComboBox tgpioProfile = new ComboBox { Width = 530, DropDownStyle = ComboBoxStyle.DropDownList };
        private readonly TextBox log = new TextBox { Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, Width = 545, Height = 155 };
        private readonly Button install = new Button { Text = "Install / repair", AutoSize = true };
        private readonly Button remove = new Button { Text = "Remove broker", AutoSize = true };
        private bool busy;
        internal SetupWindow(bool uninstall)
        {
            Text = "Time Card Hardware Setup"; ClientSize = new Size(595, 510);
            FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = false; StartPosition = FormStartPosition.CenterScreen;
            var panel = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, Padding = new Padding(20), WrapContents = false };
            string notice = "Installs the Microsoft-signed Time Card driver, optional TGPIO driver and local hardware service.\nThe Store app runs with normal user permissions. Support: clk@wiwistamp.com.";
#if QUALIFICATION
            notice += "\nLAB QUALIFICATION BUILD: the setup and broker are not production signed.";
#endif
            panel.Controls.Add(new Label { Text = notice, Width = 550, Height = 65 });
            panel.Controls.Add(new Label { Text = "Windows account to authorize for configuration (blank leaves permissions unchanged):", AutoSize = true });
            account.Text = WindowsIdentity.GetCurrent().Name;
            permissions.Items.AddRange(new object[] { "Read only (revoke configuration and maintenance)", "Configuration", "Configuration and maintenance (firmware, EEPROM, Windows clock)" });
            permissions.SelectedIndex = 1;
            panel.Controls.Add(account); panel.Controls.Add(permissions);
            panel.Controls.Add(tgpioConfiguration);
            panel.Controls.Add(new Label { Text = "Optional TGPIO driver installation (choose the actual motherboard):", AutoSize = true });
            tgpioProfile.Items.AddRange(new object[] { "Keep current TGPIO installation", "ASUS Pro WS W890E-SAGE SE", "ASUS ROG MAXIMUS Z890 EXTREME" });
            tgpioProfile.SelectedIndex = 0; panel.Controls.Add(tgpioProfile);
            panel.Controls.Add(install); panel.Controls.Add(remove); panel.Controls.Add(log); Controls.Add(panel);
            install.Click += async (sender, e) => await Execute(false);
            remove.Click += async (sender, e) => {
                if (MessageBox.Show(this, "Remove the hardware broker? The Time Card driver and other services remain installed.", Text, MessageBoxButtons.YesNo) == DialogResult.Yes)
                    await Execute(true);
            };
            FormClosing += (sender, e) => { if (busy) e.Cancel = true; };
            if (uninstall) Shown += async (sender, e) => await Execute(true);
        }
        private async Task Execute(bool uninstall)
        {
            if (busy) return;
            string sid = null;
            try
            {
                if (!uninstall && !string.IsNullOrWhiteSpace(account.Text))
                    sid = ((SecurityIdentifier)new NTAccount(account.Text.Trim()).Translate(typeof(SecurityIdentifier))).Value;
                if (sid != null && !sid.StartsWith("S-1-5-21-", StringComparison.Ordinal))
                    throw new InvalidOperationException("Choose a local or domain Windows user account.");
                busy = true; install.Enabled = remove.Enabled = account.Enabled = permissions.Enabled = tgpioProfile.Enabled = tgpioConfiguration.Enabled = false;
                bool grantMaintenance = permissions.SelectedIndex == 2;
                bool readOnly = permissions.SelectedIndex == 0;
                bool tgpioGrant = tgpioConfiguration.Checked;
                string profile = tgpioProfile.SelectedIndex == 1 ? "W890" : tgpioProfile.SelectedIndex == 2 ? "Z890" : null;
                log.Text = "Checking and installing hardware components...";
                string result = await Task.Run(() => RunSetup(uninstall, sid, grantMaintenance, readOnly, tgpioGrant, profile));
                log.Text = result;
            }
            catch (Exception ex) { log.Text = ex.Message; MessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Error); }
            finally { busy = false; install.Enabled = remove.Enabled = account.Enabled = permissions.Enabled = tgpioProfile.Enabled = tgpioConfiguration.Enabled = true; }
        }
        private static string RunSetup(bool uninstall, string sid, bool maintenance, bool readOnly, bool tgpioGrant, string profile)
        {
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
                        (uninstall ? " -Uninstall" : (sid == null ? "" : " -OperatorSid " + sid) + (maintenance ? " -Maintenance" : "") + (readOnly ? " -ReadOnly" : "") + (tgpioGrant ? " -TgpioConfiguration" : "") + (profile == null ? "" : " -TgpioProfile " + profile))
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
        [STAThread] private static void Main(string[] args)
        { Application.EnableVisualStyles(); Application.Run(new SetupWindow(args.Length == 1 && args[0] == "/uninstall")); }
    }
}
