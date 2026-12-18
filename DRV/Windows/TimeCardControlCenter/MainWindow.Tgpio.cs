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
        private DispatcherTimer setupWatch = null;
        private readonly Stopwatch setupElapsed = new Stopwatch();
        private bool checkingTgpio;
        private bool installingHardware = false;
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
            if (checkingTgpio || installingHardware || TgpioPage.HasSession) return;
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
            if (state.CanSetUp && state.Reason == "The local hardware broker is missing or stopped.")
                SetupReason.Text = "Set up this PC once to monitor both timing pins.";
            SetupAction.Content = "Set up hardware";
            SetupDetails.Text = "Studio will install the Time Card and TGPIO drivers and the local hardware broker. " +
                "Approve the Windows administrator prompt to continue. No PCIe card is required.";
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

        private async void TgpioSetup_Click(object sender, RoutedEventArgs e)
        {
            await RequestHardwareSetupAsync();
        }

        private async Task RequestHardwareSetupAsync()
        {
            if (checkingTgpio || installingHardware || setupElapsed.IsRunning || !SetupAction.IsVisible || !SetupAction.IsEnabled) return;
            try
            {
#if PORTABLE_HARDWARE_SETUP
                await InstallHardwareAsync();
#else
                // The Store app opens documentation only. The administrator
                // obtains and runs the separate signed installer outside Studio.
                int generation = setupGeneration;
                SetupAction.IsEnabled = false;
                try
                {
                    await Task.Run(() => {
                        using (Process.Start(new ProcessStartInfo(
                            "https://github.com/ahmadexp/TGPIO/tree/main/windows#first-time-setup")
                            { UseShellExecute = true })) { }
                    });
                }
                finally { SetupAction.IsEnabled = true; }
                if (generation != setupGeneration || !TgpioHost.IsVisible) return;
                if (setupWatch == null)
                {
                    setupWatch = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
                    setupWatch.Tick += SetupWatch_Tick;
                }
                SetupAction.IsEnabled = false;
                SetupProgress.Text = "Checking every 5 seconds for up to 5 minutes. Leave this panel to cancel.";
                setupElapsed.Restart();
                setupWatch.Start();
#endif
            }
            catch (Win32Exception ex) when (ex.NativeErrorCode == 1223)
            {
                SetupProgress.Text = "Setup was canceled.";
            }
            catch (Exception ex)
            {
                SetupProgress.Text = "Setup could not start. " + ex.Message;
            }
        }

#if PORTABLE_HARDWARE_SETUP
        private async Task InstallHardwareAsync()
        {
            if (installingHardware || checkingTgpio || !SetupAction.IsVisible || TgpioPage.HasSession) return;
            if (!CanChangeDevice(false) || connecting || deviceSwitching || client != null)
            {
                SetupProgress.Text = "A Time Card session is active. Finish your work and reopen Studio to set up hardware.";
                return;
            }
            int generation = setupGeneration;
            installingHardware = true;
            SetupAction.IsEnabled = SetupRetry.IsEnabled = false;
            SetupBusy.Visibility = Visibility.Visible;
            SetupBusy.IsIndeterminate = true;
            SetupHeading.Text = "Setting up hardware";
            SetupProgress.Text = "Approve the Windows prompt, then wait while Studio sets up your hardware.";
            int result;
            try
            {
                result = await Task.Run(() => PortableHardwareSetup.Install());
            }
            finally
            {
                installingHardware = false;
                SetupAction.IsEnabled = SetupRetry.IsEnabled = true;
                SetupBusy.Visibility = Visibility.Collapsed;
                SetupBusy.IsIndeterminate = false;
                SetupHeading.Text = "Set up motherboard timing";
            }
            if (result != 0)
            {
                SetupProgress.Text = result == 3010 ? "Setup completed. Restart Windows, then reopen Studio." :
                    result == 50 ? "This motherboard is not supported by this setup package." :
                    result == 170 ? "Stop active timing applications and pin outputs, then try again." :
                    "Setup did not finish (" + result + "). Open Hardware Setup from the extracted folder for diagnostics.";
                return;
            }
            SetupProgress.Text = "Checking the hardware broker and driver...";
            if (generation != setupGeneration || !TgpioHost.IsVisible)
            {
                SetupProgress.Text = "Setup finished. Choose Check and connect to start monitoring.";
                return;
            }
            await RefreshTgpioAvailabilityAsync(true);
            if (TgpioSetupView.IsVisible)
                SetupProgress.Text = "Setup finished. Choose Check and connect once Windows has loaded the driver.";
        }
#endif
    }
}
