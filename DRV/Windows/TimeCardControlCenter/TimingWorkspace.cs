// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace TimeCardControlCenter
{
    internal sealed class TimingWorkspace : Grid, IDisposable
    {
        private readonly string home = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Time Card Studio", "Timing");
        private readonly WebView2 surface = new WebView2();
        private readonly TextBlock status = new TextBlock { VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
        private readonly TextBlock reading = new TextBlock { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(10,0,10,0) };
        private readonly Dictionary<string, Button> tabs = new Dictionary<string, Button>();
        private readonly JavaScriptSerializer json = new JavaScriptSerializer();
        private readonly Button compare, stop;
        private string restoreScript;
        private Process helper;
        private int port, generation;
        private bool ready, disposed, busy, opening, recording;
        private string selected = "design", lastDraft = "";
        private string HostFile { get { return Path.Combine(home,"host.txt"); } }
        private string DraftFile { get { return Path.Combine(home,"draft.json"); } }

        private static Button ActionButton(string title, Action clicked)
        {
            var b = new Button { Content = title, Margin = new Thickness(3,2,3,2), Padding = new Thickness(9,6,9,6), MinWidth=0 };
            b.SetResourceReference(StyleProperty, "SecondaryButton");
            b.Click += (s,e) => clicked();
            return b;
        }

        public TimingWorkspace()
        {
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition());
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var nav = new WrapPanel { Margin = new Thickness(5,3,5,3) };
            string[] ids = { "design","hostpage","bench","charts","logs","stickpage","boxpage","measure" };
            string[] names = { "Designer","Clocks & ports","Servo lab","Analyzer","Logbook","Time Stick","PTPBox","Measurements" };
            for(int i=0;i<ids.Length;i++)
            {
                string id=ids[i];
                if ((id == "stickpage" || id == "boxpage") &&
                    !Directory.Exists(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "Timing", "vendor",
                        id == "stickpage" ? "stick" : "ptpbox"))) continue;
                tabs[id] = ActionButton(names[i], () => Select(id));
                nav.Children.Add(tabs[id]);
            }
            Children.Add(nav);
            SetRow(surface,1);
            Children.Add(surface);
            var footer = new DockPanel { Margin = new Thickness(7,3,7,3) };
            footer.Children.Add(ActionButton("Timing host…", Settings));
            stop = ActionButton("Stop jobs", () => Run("window.studio.halt()"));
            DockPanel.SetDock(stop,Dock.Right);
            footer.Children.Add(stop);
            compare = ActionButton("Plan comparisons", () => Run("window.studio.compare()"));
            compare.IsEnabled = stop.IsEnabled = false;
            DockPanel.SetDock(compare,Dock.Right);
            footer.Children.Add(compare);
            DockPanel.SetDock(reading,Dock.Right);
            footer.Children.Add(reading);
            status.Margin = new Thickness(9,0,0,0);
            footer.Children.Add(status);
            SetRow(footer,2);
            Children.Add(footer);
            Loaded += LoadedWorkspace;
        }

        // The Win32 child surface is absent from WPF RenderTargetBitmap.
        internal async Task<DrawingVisual> CaptureSurface(UIElement root)
        {
            if (!ready || disposed || surface.CoreWebView2 == null) return null;
            using (var png = new MemoryStream())
            {
                await surface.CoreWebView2.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Png, png);
                if (disposed || !surface.IsVisible) return null;
                png.Position = 0;
                var frame = BitmapFrame.Create(png, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);
                var layer = new DrawingVisual();
                using (var drawing = layer.RenderOpen())
                    drawing.DrawImage(frame, new Rect(surface.TranslatePoint(new Point(), root), surface.RenderSize));
                return layer;
            }
        }

        private void LoadedWorkspace(object sender, RoutedEventArgs e)
        {
            Loaded -= LoadedWorkspace;
            Start("",false,false);
        }

        private void Select(string id)
        {
            selected=id;
            Run("window.studio.select("+json.Serialize(id)+")");
        }

        private async void Run(string code)
        {
            if(!ready || disposed)return;
            try { await surface.ExecuteScriptAsync(code); }
            catch(Exception ex) { if(!disposed) status.Text=ex.Message; }
        }

        public void Sample(TimeCardSnapshot snapshot)
        {
            if(!ready)return;
            Run("window.studio.sample("+json.Serialize(new {
                name="Time Card · UTC",t=DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
                offset=snapshot.OffsetNanoseconds, bracket=snapshot.SamplingWindowNanoseconds
            })+")");
        }

        private bool Own(string address, bool frame)
        {
            Uri u;
            return Uri.TryCreate(address, UriKind.Absolute, out u) && u.Scheme=="http" && u.Host=="127.0.0.1" &&
                (u.Port==port || (frame && u.Port==port+1));
        }

        private async Task Initialize()
        {
            // WebView2 data folders cannot be shared across Windows logon sessions.
            string profile = Path.GetFileNameWithoutExtension(AppDomain.CurrentDomain.FriendlyName);
            using (var current = Process.GetCurrentProcess())
                profile += "-" + current.SessionId;
            var environment = await CoreWebView2Environment.CreateAsync(null, Path.Combine(home,"Renderer",profile));
            if(disposed)return;
            await surface.EnsureCoreWebView2Async(environment);
            var core=surface.CoreWebView2;
            core.Settings.AreDevToolsEnabled=false;
            core.Settings.AreDefaultContextMenusEnabled=false;
            core.Settings.IsStatusBarEnabled=false;
            core.Settings.AreHostObjectsAllowed=false;
            core.NavigationStarting += (s,e) => e.Cancel = !Own(e.Uri,false);
            core.FrameNavigationStarting += (s,e) => e.Cancel = !Own(e.Uri,true) && e.Uri!="about:blank";
            core.NewWindowRequested += (s,e) => e.Handled=true;
            core.PermissionRequested += async (s,e) => {
                using (var pending = e.GetDeferral())
                {
                    await Task.Yield();
                    bool midi = e.PermissionKind == CoreWebView2PermissionKind.MidiSystemExclusiveMessages;
                    e.State = !disposed && midi && Own(e.Uri,false) && MessageBox.Show(Window.GetWindow(this),
                        "Allow the Time Stick controls to communicate with local MIDI devices?",
                        "Time Stick",MessageBoxButton.YesNo,MessageBoxImage.Question)==MessageBoxResult.Yes ?
                        CoreWebView2PermissionState.Allow : CoreWebView2PermissionState.Deny;
                }
            };
            core.WebMessageReceived += Message;
            core.ProcessFailed += (s,e) => {
                if(!disposed && (e.ProcessFailedKind==CoreWebView2ProcessFailedKind.BrowserProcessExited ||
                    e.ProcessFailedKind==CoreWebView2ProcessFailedKind.RenderProcessExited)){
                    End();
                    status.Text="Timing renderer stopped. Use Timing host to restart.";
                }
            };
            core.DownloadStarting += async (s,e) => {
                using (var pending = e.GetDeferral())
                {
                    await Task.Yield();
                    if (disposed) { e.Cancel=true; return; }
                    var dialog=new Microsoft.Win32.SaveFileDialog { FileName=Path.GetFileName(e.ResultFilePath), OverwritePrompt=true };
                    if(dialog.ShowDialog(Window.GetWindow(this))==true) e.ResultFilePath=dialog.FileName;
                    else e.Cancel=true;
                    e.Handled=true;
                }
            };
        }

        private void Message(object sender, CoreWebView2WebMessageReceivedEventArgs e)
        {
            if(!Own(e.Source,false)||disposed)return;
            try
            {
                var d=json.Deserialize<Dictionary<string,object>>(e.WebMessageAsJson);
                if((string)d["kind"]=="draft")
                {
                    string text=(string)d["text"];
                    if(text.Length<=512000 && lastDraft!=text){File.WriteAllText(DraftFile,text);lastDraft=text;}
                    return;
                }
                if((string)d["kind"]!="status")return;
                string page=(string)d["page"];
                if(!ready)
                {
                    ready=true;
                    if(page!=selected){Select(selected);return;}
                }
                selected=page;
                foreach(var item in tabs)
                {
                    item.Value.FontWeight = item.Key==page ? FontWeights.Bold : FontWeights.Normal;
                    item.Value.SetResourceReference(Button.BackgroundProperty, item.Key==page ? "AccentBrush" : "PanelRaisedBrush");
                    if (item.Key == page)
                        item.Value.Foreground = Brushes.Black;
                    else
                        item.Value.SetResourceReference(Button.ForegroundProperty, "TextBrush");
                }
                recording=(bool)d["recording"];
                compare.IsEnabled = !String.IsNullOrEmpty(d["host"] as string);
                stop.IsEnabled = Convert.ToInt32(d["running"]) > 0;
                busy = (bool)d["device"] || stop.IsEnabled;
                status.Text=(string)d["mode"];
                status.ToolTip=status.Text;
                reading.Text=d["value"]==null ? "" : String.Format("{0:G6} ns",Convert.ToDouble(d["value"]));
                reading.ToolTip=(string)d["label"];
            }
            catch(Exception ex){status.Text=ex.Message;}
        }

        public bool CanLeave()
        {
            if(recording){MessageBox.Show(Window.GetWindow(this),"Finish recording in Logbook first.","Timing workspace");return false;}
            return !busy || MessageBox.Show(Window.GetWindow(this),"Stop the timing session and disconnect its devices?",
                "Active timing session", MessageBoxButton.YesNo, MessageBoxImage.Warning)==MessageBoxResult.Yes;
        }

        private void Settings()
        {
            if(opening)return;
            var owner=Window.GetWindow(this);
            var panel=new StackPanel { Margin=new Thickness(20) };
            var dialog=new Window {Title="Timing host",Owner=owner,Content=panel,Width=480,SizeToContent=SizeToContent.Height,
                WindowStartupLocation=WindowStartupLocation.CenterOwner,ResizeMode=ResizeMode.NoResize,Background=owner.Background, Foreground=owner.Foreground};
            panel.Children.Add(new TextBlock { Text="Linux SSH host or alias",FontSize=16,Margin=new Thickness(0,0,0,9) });
            var host=new TextBox { Text=File.Exists(HostFile)?File.ReadAllText(HostFile):"user@timing-host",Padding=new Thickness(6)};
            panel.Children.Add(host);
            var sudo=new CheckBox { Content="Use noninteractive sudo for PHC access",Margin=new Thickness(0,14,0,6) };
            var control=new CheckBox { Content="Allow reviewed clock and pin changes",Margin=new Thickness(0,4,0,6) };
            panel.Children.Add(sudo);panel.Children.Add(control);
            panel.Children.Add(new TextBlock { Text="Uses the current Windows user’s OpenSSH identity and verified host keys. Switching sessions clears traces. Save your recordings first. Hardware changes can affect other network clocks.",TextWrapping=TextWrapping.Wrap, Margin=new Thickness(0,10,0,12) });
            var row=new WrapPanel();
            row.Children.Add(ActionButton("Connect",()=>{
                if(!Regex.IsMatch(host.Text,@"\A[a-zA-Z0-9_][a-zA-Z0-9_@.:-]{0,180}\z"))
                {MessageBox.Show(dialog,"Enter an SSH host name, alias or user@host.");return;}
                if(control.IsChecked==true && MessageBox.Show(dialog,"Allow clock and pin control for this session? Each plan still requires review.","Timing control",MessageBoxButton.YesNo)!=MessageBoxResult.Yes)return;
                dialog.DialogResult=true;
            }));
            row.Children.Add(ActionButton("Work offline",()=>{host.Text="";dialog.DialogResult=true;}));
            row.Children.Add(ActionButton("Cancel",()=>dialog.Close()));
            panel.Children.Add(row);
            if(dialog.ShowDialog()==true && CanLeave())Start(host.Text,sudo.IsChecked==true,control.IsChecked==true);
        }

        private async void Start(string host,bool sudo,bool control)
        {
            End();
            opening=true;
            int stamp=generation;
            status.Text="Starting timing engine…";
            try
            {
                Directory.CreateDirectory(home);
                if(host.Length>0)File.WriteAllText(HostFile,host);
                if(surface.CoreWebView2==null)await Initialize();
                if(disposed||stamp!=generation)return;
                var dir=Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"Timing");
                string observer = File.Exists(Path.Combine(dir, "vendor", "observer", "ptpbox_agent.py")) ? " --observe" : "";
                var args="-I -B -u studio.py --native "+(host.Length==0 ? "--offline" : "--ssh "+host+observer+(sudo?" --sudo":"")+(control?" --control":""));
                var info=new ProcessStartInfo(Path.Combine(dir,"python.exe"),args) { WorkingDirectory=dir,CreateNoWindow=true,
                    UseShellExecute=false,RedirectStandardOutput=true,RedirectStandardInput=true,RedirectStandardError=true };
                var active=Process.Start(info);
                helper=active;
                active.BeginErrorReadLine();
                var task=active.StandardOutput.ReadLineAsync();
                if(await Task.WhenAny(task,Task.Delay(15000))!=task)throw new TimeoutException("Timing engine startup timed out.");
                if(disposed||stamp!=generation)return;
                var url=await task;
                Uri endpoint;
                if(!Uri.TryCreate(url,UriKind.Absolute,out endpoint)||endpoint.Host!="127.0.0.1"||endpoint.Scheme!="http"||!endpoint.AbsolutePath.StartsWith("/start/",StringComparison.Ordinal))
                    throw new IOException("The timing engine could not start.");
                port=endpoint.Port;
                if (restoreScript != null)
                {
                    surface.CoreWebView2.RemoveScriptToExecuteOnDocumentCreated(restoreScript);
                    restoreScript = null;
                }
                if(File.Exists(DraftFile)){
                    lastDraft=File.ReadAllText(DraftFile);
                    restoreScript = await surface.CoreWebView2.AddScriptToExecuteOnDocumentCreatedAsync(
                        "if(self===top&&location.port==='"+port+"')localStorage.setItem('studio-draft',"+json.Serialize(lastDraft)+");");
                }
                if(!disposed&&stamp==generation)surface.CoreWebView2.Navigate(url);
            }
            catch(Exception ex){if(!disposed){End();status.Text=ex.Message;status.ToolTip=ex.ToString();}}
            finally{opening=false;}
        }

        private void End()
        {
            generation++;ready=false;busy=false;port=0;
            recording=false;
            stop.IsEnabled=compare.IsEnabled=false;
            reading.Text="";
            var process=helper;helper=null;
            if(process==null)return;
            try{process.StandardInput.Close();}catch(IOException){}
            Task.Run(()=>{using(process){if(!process.WaitForExit(15000))process.Kill();}});
        }

        public void Dispose()
        {
            disposed=true;End();surface.Dispose();
        }
    }
}
