// SPDX-License-Identifier: BSD-3-Clause
using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;
using Microsoft.Win32;

namespace TimeCardControlCenter
{
    public partial class MainWindow
    {
        private bool calibrating;
        private async void OpenCalibration(object sender, RoutedEventArgs e)
        {
            if (calibrating || !CanSampleGnssLed() || discipline != null)
            { MessageBox.Show(this,"Stop active discipline and receiver operations before measuring."); return; }
            calibrating=true;
            try
            {
                await WaitForGnssLedReadAsync();
                var devices=await Task.Run(()=>TimeCardClient.EnumerateDevices().ToArray());
                if (IsLoaded) new CalibrationWindow(devices) { Owner=this }.ShowDialog();
            }
            catch (Exception ex) { MessageBox.Show(this,ex.Message); }
            finally { calibrating=false; }
        }
    }

    public partial class CalibrationWindow : Window
    {
        private readonly TimeCardDeviceDescriptor[] targets;
        private CancellationTokenSource stop;
        private CalibrationReport last;
        internal CalibrationWindow(TimeCardDeviceDescriptor[] devices)
        {
            InitializeComponent();
            Reference.ItemsSource=devices.Where(d=>d.IsAccessible && d.BoardName=="WiWi Time Card").ToArray();
            targets=devices.Where(d=>d.IsAccessible && d.BoardName=="ADVA Time Card X1").ToArray();
            Target.Items.Add("No PTM target");
            foreach (var d in targets) Target.Items.Add(d.DisplayName);
            Target.SelectedIndex=targets.Length==1 ? 1 : 0;
            if (Reference.Items.Count==1) Reference.SelectedIndex=0;
            if (Reference.Items.Count==0) { State.Text="Connect a WiWi card to use GNSS1."; Start.IsEnabled=false; }
            Closing+=(s,e)=>{ if(stop!=null){e.Cancel=true;stop.Cancel();State.Text="Restoring GNSS1…";} };
        }
        private void Stop_Click(object sender,RoutedEventArgs e) { if(stop!=null) stop.Cancel(); }
        private async void Start_Click(object sender,RoutedEventArgs e)
        {
            var reference=Reference.SelectedItem as TimeCardDeviceDescriptor;
            if(reference==null){State.Text="Select a WiWi reference.";return;}
            var test=new GnssCalibration(reference.DevicePath,Target.SelectedIndex==0 ? null :
                targets[Target.SelectedIndex-1].DevicePath,new[]{60,120,300}[Duration.SelectedIndex],InitializePort.IsChecked==true);
            stop=new CancellationTokenSource();
            Start.IsEnabled=Options.IsEnabled=Export.IsEnabled=false; Stop.IsEnabled=true;
            last=null; Progress.Value=0; Selection.Items.Clear(); Rows.Children.Clear(); Chart.Children.Clear();
            State.Text="Checking receiver and clock access…"; Health.Text=Warning.Text=Upper.Text=Lower.Text=Span.Text="";
            try { await Task.Run(()=>test.Run(stop.Token,r=>Dispatcher.Invoke(()=>Display(r)))); }
            catch(OperationCanceledException){Dispatcher.Invoke(()=>{State.Text="Stopped · no correction applied";});}
            catch(Exception ex){Dispatcher.Invoke(()=>{State.Text=ex.Message;});}
            finally
            {
                Dispatcher.Invoke(() => {
                    stop.Dispose(); stop=null; Stop.IsEnabled=false; Start.IsEnabled=Options.IsEnabled=true;
                    Export.IsEnabled=last!=null && last.Finished;
                });
            }
        }
        private void Display(CalibrationReport r)
        {
            last=r; State.Text=r.State;
            Progress.Maximum=r.Seconds; Progress.Value=r.Elapsed;
            Health.Text=String.Format("{0} / {1} s    ·    {2} PPS    ·    {3} SV    ·    {4} fixes    ·    {5} TIM-TP    ·    {6} PTM pairs    ·    Max RTT {7} ns",
                r.Elapsed,r.Seconds,r.Edges,r.Satellites,r.Fixes,r.Pulses,r.PtmPairs,r.MaxRttNs);
            if (r.X1MinusRootPpm.HasValue) Health.Text+="    ·    X1 vs root "+r.X1MinusRootPpm.Value.ToString("+0.00000;-0.00000;0")+" ppm";
            Warning.Text=(r.Supervisor==0 ? "" : "PPS supervisor 0x"+r.Supervisor.ToString("X2")+" · reference uses separate GNSS1 capture. ")+(r.Restored ? "Capture restored." : "");
            if (Selection.Items.Count==0)
            {
                foreach(var t in r.Traces) Selection.Items.Add(t.Clock);
                Selection.SelectedIndex=r.Traces.Length-1;
            }
            Rows.Children.Clear();
            AddRow("Clock","Drift (ppm)","Correction (ppm)","RMS (ns)","Loss/gain (ms/day)");
            foreach(var t in r.Traces)
                AddRow(t.Clock,r.Edges<2 ? "…" : t.Ppm.ToString("+0.00000;-0.00000;0"),
                    t.CorrectionPpm.HasValue ? t.CorrectionPpm.Value.ToString("+0.00000;-0.00000;0") : (r.Finished?"Unavailable":"Pending"),
                    r.Edges<2 ? "…" : t.ResidualNs.ToString("F1"),r.Edges<2 ? "…" : (t.Ppm*86.4).ToString("F3"));
            Draw();
        }
        private void AddRow(params string[] cells)
        {
            var grid=new System.Windows.Controls.Primitives.UniformGrid{Rows=1,Columns=cells.Length};
            foreach(string cell in cells) grid.Children.Add(new TextBlock { Text=cell,Margin=new Thickness(0,4,0,4),
                FontWeight=Rows.Children.Count==0 ? FontWeights.SemiBold : FontWeights.Normal });
            Rows.Children.Add(grid);
        }
        private void SelectTrace(object sender, SelectionChangedEventArgs e){ Draw(); }
        private void ResizePlot(object sender,SizeChangedEventArgs e){ Draw(); }
        private void Draw()
        {
            if(last==null || last.Edges<2 || Selection.SelectedIndex<0) return;
            var y=last.Traces[Selection.SelectedIndex].PhaseNs;
            double min=y.Min(),max=y.Max(),span=Math.Max(1,max-min),w=Chart.ActualWidth,h=Chart.Height;
            Chart.Children.Clear();
            Upper.Text=(max/1000).ToString("F4"); Lower.Text=(min/1000).ToString("F4");
            Span.Text="0 to "+(y.Count-1)+" s";
            var line=new Polyline { Stroke=(Brush)FindResource("CyanBrush"),StrokeThickness=2 };
            for(int i=0;i<y.Count;i++)line.Points.Add(new Point(i*w/(y.Count-1),2+(h-4)*(max-y[i])/span));
            Chart.Children.Add(line);
        }
        private void Export_Click(object sender,RoutedEventArgs e)
        {
            var dlg=new SaveFileDialog { Filter="Calibration data (*.csv)|*.csv", FileName="GNSS-calibration.csv" };
            if (dlg.ShowDialog(this)==true)
                try { File.WriteAllText(dlg.FileName,last.Csv()); }
                catch(Exception ex){State.Text=ex.Message;}
        }
    }
}
