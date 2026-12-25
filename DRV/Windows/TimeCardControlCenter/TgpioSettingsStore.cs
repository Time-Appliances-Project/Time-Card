// Copyright (c) 2026 Ahmad Byagowi.
using System;
using System.IO;
using System.Web.Script.Serialization;

namespace TimeCardControlCenter
{
    internal static class TgpioSettingsStore
    {
        internal static string DefaultPath { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TimeCardControlCenter", "tgpio.json"); } }
        internal static TgpioSettings Load(string path)
        {
            if (!File.Exists(path)) return new TgpioSettings();
            if (new FileInfo(path).Length > 65536) throw new InvalidDataException("The TGPIO settings file exceeds 64 KiB.");
            var serializer = new JavaScriptSerializer { MaxJsonLength = 65536, RecursionLimit = 16 };
            TgpioSettings settings = serializer.Deserialize<TgpioSettings>(File.ReadAllText(path));
            Validate(settings); return settings;
        }
        internal static void Save(string path, TgpioSettings settings)
        {
            Validate(settings);
            string directory = Path.GetDirectoryName(Path.GetFullPath(path)); Directory.CreateDirectory(directory);
            string temporary = Path.Combine(directory, ".tgpio-" + Guid.NewGuid().ToString("N") + ".tmp");
            try
            {
                File.WriteAllText(temporary, new JavaScriptSerializer().Serialize(settings));
                if (File.Exists(path)) File.Replace(temporary, path, null);
                else File.Move(temporary, path);
            }
            finally { if (File.Exists(temporary)) File.Delete(temporary); }
        }
        internal static void Validate(TgpioSettings settings)
        {
            if (settings == null || settings.SchemaVersion != 1 || settings.Pins == null || settings.Pins.Length != 2 ||
                settings.PollMilliseconds < 1 || settings.PollMilliseconds > 1000 || settings.HistoryLimit < 100 || settings.HistoryLimit > 100000 ||
                settings.StartBlock > 1 || Math.Abs(settings.CableCorrectionNanoseconds) > 1000000000000m ||
                settings.ExpectedInputPeriodNanoseconds < 1 || settings.ExpectedInputPeriodNanoseconds > 3600000000000m ||
                (uint)settings.ClockMode > 2 || Math.Abs(settings.ClockOffsetNanoseconds) > 1000000000000000m || Math.Abs(settings.RateTrimPartsPerBillion) > 500000m)
                throw new InvalidDataException("Invalid TGPIO settings. Check the capture period, history size, and calibration limits.");
            TgpioPair.Validate(settings.PairPeriodNanoseconds, settings.PairPhaseDegrees);
            foreach (TgpioPinSettings pin in settings.Pins)
                if (pin == null || (uint)pin.Direction > 2 || (uint)pin.Edge > 2 || pin.PeriodNanoseconds < 2 ||
                    pin.PeriodNanoseconds > 86400000000000m || pin.DutyPercent <= 0 || pin.DutyPercent >= 100 ||
                    Math.Abs(pin.PhaseNanoseconds) > 3600000000000m || pin.StartDelayNanoseconds < 50000000m ||
                    pin.StartDelayNanoseconds > 3600000000000m || pin.PulseNanoseconds < 50000000m || pin.PulseNanoseconds > 3600000000000m)
                    throw new InvalidDataException("Invalid TGPIO pin settings. Pulse width and start delay must be at least 50 ms.");
        }
    }
}
