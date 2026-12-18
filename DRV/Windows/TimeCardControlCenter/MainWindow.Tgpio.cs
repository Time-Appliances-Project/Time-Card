using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;

namespace TimeCardControlCenter
{
    public partial class MainWindow
    {
        private DispatcherTimer setupWatch;
        private readonly Stopwatch setupElapsed = new Stopwatch();
        private bool checkingTgpio;
        private int setupGeneration;

        private void StopSetupWatch()
        {
            setupGeneration++;
            if (setupWatch != null) setupWatch.Stop();
            setupElapsed.Reset();
        }

        private async void TgpioHost_VisibilityChanged(object sender, DependencyPropertyChangedEventArgs e)
        {
            if (TgpioHost == null || SetupProgress == null) return;
            if (!TgpioHost.IsVisible)
            {
                StopSetupWatch();
                SetupProgress.Text = "";
            }
            else if (TgpioSetupView.Visibility == Visibility.Visible)
                await RefreshTgpioAvailabilityAsync();
        }

        private async Task RefreshTgpioAvailabilityAsync(bool connect = false)
        {
            if (checkingTgpio || TgpioPage.HasSession) return;
            checkingTgpio = true;
            int generation = setupGeneration;
            SetupRetry.IsEnabled = SetupAction.IsEnabled = false;
            try
            {
                TgpioSetup state = await Task.Run(() => TgpioSetup.Check(TgpioClient.Probe, TgpioSetup.LocalBoard));
                if (generation != setupGeneration || TgpioPage.HasSession) return;
                if (PresentTgpioSetup(state, connect)) await TgpioPage.ConnectAfterSetupAsync();
            }
            finally
            {
                checkingTgpio = false;
                SetupRetry.IsEnabled = true;
                SetupAction.IsEnabled = !setupElapsed.IsRunning;
            }
        }

        private bool PresentTgpioSetup(TgpioSetup state, bool connect)
        {
            TgpioSetupView.Visibility = state.Ready ? Visibility.Collapsed : Visibility.Visible;
            TgpioPage.Visibility = state.Ready ? Visibility.Visible : Visibility.Collapsed;
            if (state.Ready)
            {
                bool startMonitoring = (connect || setupElapsed.IsRunning) && TgpioHost.IsVisible;
                StopSetupWatch();
                SetupProgress.Text = "";
                return startMonitoring;
            }
            SetupHeading.Text = state.CanSetUp ? "Set up motherboard timing" : "TGPIO is unavailable";
            SetupReason.Text = state.Reason;
            SetupInstructions.Visibility = state.CanSetUp ? Visibility.Visible : Visibility.Collapsed;
            SetupProfile.Text = state.Profile;
            SetupAction.Visibility = SetupInstructions.Visibility;
#if PORTABLE_HARDWARE_SETUP
            SetupAction.Content = "Run Hardware Setup";
#endif
            if (!state.CanSetUp || setupElapsed.Elapsed >= TimeSpan.FromMinutes(5))
            {
                StopSetupWatch();
                SetupProgress.Text = state.CanSetUp ? "Automatic checks ended. Choose Check and connect to retry." : "";
            }
            return false;
        }

        private async void TgpioRetry_Click(object sender, RoutedEventArgs e)
        {
            await RefreshTgpioAvailabilityAsync(true);
        }

        private async void SetupWatch_Tick(object sender, EventArgs e)
        {
            await RefreshTgpioAvailabilityAsync();
        }

        private void TgpioSetup_Click(object sender, RoutedEventArgs e)
        {
            if (checkingTgpio || setupElapsed.IsRunning || !SetupAction.IsVisible) return;
            try
            {
#if PORTABLE_HARDWARE_SETUP
                PortableHardwareSetup.Launch();
#else
                // The Store app opens documentation only. The administrator
                // obtains and runs the separate signed installer outside Studio.
                using (Process.Start(new ProcessStartInfo(
                    "https://github.com/ahmadexp/TGPIO/tree/main/windows#first-time-setup")
                    { UseShellExecute = true })) { }
#endif
                if (setupWatch == null)
                {
                    setupWatch = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
                    setupWatch.Tick += SetupWatch_Tick;
                }
                SetupAction.IsEnabled = false;
                SetupProgress.Text = "Checking every 5 seconds for up to 5 minutes. Leave this panel to cancel.";
                setupElapsed.Restart();
                setupWatch.Start();
            }
            catch (Win32Exception ex) when (ex.NativeErrorCode == 1223)
            {
                SetupProgress.Text = "Setup was canceled.";
            }
            catch (Exception ex)
            {
                SetupProgress.Text = "Could not open setup. " + ex.Message;
            }
        }
    }
}
