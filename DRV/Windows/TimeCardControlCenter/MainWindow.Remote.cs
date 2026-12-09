// SPDX-License-Identifier: BSD-3-Clause
using System.Windows;
namespace TimeCardControlCenter
{
    public partial class MainWindow
    {
        private void OpenRemoteTimeCard_Click(object sender, RoutedEventArgs e)
        {
            if (refreshing || connecting || flashUpdating || timingRefreshing || sensorsRefreshing ||
                i2cRefreshing || atomicRefreshing || ledAutomationUpdating || ledControlsUpdating || subsystemsRefreshing ||
                uartMonitorCancellation != null || nativeDisciplineEngine != null)
            {
                MessageBox.Show(this, "Wait for the current hardware operation to finish and stop local acquisition before opening a remote card.", "Local acquisition active");
                return;
            }
            refreshTimer.Stop();
            try { new RemoteWindow { Owner = this, WindowStartupLocation = WindowStartupLocation.CenterOwner }.ShowDialog(); }
            finally { refreshTimer.Start(); }
        }
    }
}
