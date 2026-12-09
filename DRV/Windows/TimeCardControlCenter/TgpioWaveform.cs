// Copyright (c) 2026 Ahmad Byagowi.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Windows;
using System.Windows.Media;

namespace TimeCardControlCenter
{
    // A bounded trace of measured ART intervals or bipolar TDC results.
    internal sealed class TgpioWaveform : FrameworkElement
    {
        private readonly Queue<decimal> values = new Queue<decimal>();
        internal string UnitLabel { get; set; }
        internal void Add(decimal value) { values.Enqueue(value); while (values.Count > 300) values.Dequeue(); InvalidateVisual(); }
        internal void Clear() { values.Clear(); InvalidateVisual(); }
        protected override void OnRender(DrawingContext dc)
        {
            base.OnRender(dc);
            double w = ActualWidth, h = ActualHeight;
            if (w < 100 || h < 60) return;
            dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromRgb(10, 23, 37)), null, new Rect(0, 0, w, h), 8, 8);
            var label = new SolidColorBrush(Color.FromRgb(146, 170, 191));
            var grid = new Pen(new SolidColorBrush(Color.FromRgb(35, 61, 82)), 1);
            for (int i = 1; i < 4; i++) dc.DrawLine(grid, new Point(12, i * (h - 26) / 4), new Point(w - 12, i * (h - 26) / 4));
            decimal[] data = values.ToArray();
            string text = "Waiting for hardware captures";
            if (data.Length > 0)
            {
                decimal min = data[0], max = data[0];
                foreach (decimal value in data) { min = Math.Min(min, value); max = Math.Max(max, value); }
                text = string.Format(CultureInfo.InvariantCulture, "{0:0.###} to {1:0.###} {2} | latest {3:0.###}", min, max, UnitLabel ?? "ns", data[data.Length - 1]);
                decimal range = Math.Max(max - min, 1m);
                var pen = new Pen(new SolidColorBrush(Color.FromRgb(65, 216, 179)), 1.5);
                Point previous = new Point();
                for (int i = 0; i < data.Length; i++)
                {
                    var point = new Point(12 + i * (w - 24) / Math.Max(1, data.Length - 1), 12 + (double)((max - data[i]) / range) * (h - 48));
                    if (i > 0) dc.DrawLine(pen, previous, point);
                    else dc.DrawEllipse(pen.Brush, null, point, 2, 2);
                    previous = point;
                }
            }
            dc.DrawText(new FormattedText(text, CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
                new Typeface("Segoe UI"), 11, label, VisualTreeHelper.GetDpi(this).PixelsPerDip), new Point(12, h - 22));
        }
    }
}
