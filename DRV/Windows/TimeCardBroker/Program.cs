using System;
using System.Reflection;
using System.Runtime.InteropServices;
using System.ServiceProcess;

[assembly: AssemblyTitle("Time Card Hardware Broker")]
[assembly: AssemblyDescription("Authorized local access to Time Card hardware")]
[assembly: AssemblyCompany("Ahmad Byagowi")]
[assembly: AssemblyProduct("Time Card Hardware Setup")]
[assembly: AssemblyCopyright("Copyright Ahmad Byagowi and Time Card contributors")]
[assembly: AssemblyVersion("1.56.0.0")]
[assembly: AssemblyFileVersion("1.56.0.0")]
[assembly: ComVisible(false)]
namespace TimeCardControlCenter
{
    internal sealed class HardwareBrokerService : ServiceBase
    {
        private BrokerServer server;
#if PACKAGED_BROKER
        private System.Threading.Timer idleTimer;

        private void CheckIdle(object state)
        {
            BrokerServer active = server;
            if (active != null && active.TryDrainIdle()) Stop();
        }
#endif
        private HardwareBrokerService()
        { ServiceName = BrokerProtocol.ServiceName; CanShutdown = true; }
        protected override void OnStart(string[] arguments)
        {
            BrokerServer started = new BrokerServer();
            try
            {
                started.Start();
                server = started;
#if PACKAGED_BROKER
                idleTimer = new System.Threading.Timer(CheckIdle, null, 1000, 500);
#endif
            }
            catch { started.Dispose(); throw; }
        }
        protected override void OnStop()
        {
            RequestAdditionalTime(125000);
            StopServer();
        }
        private void StopServer()
        {
#if PACKAGED_BROKER
            var timer = System.Threading.Interlocked.Exchange(ref idleTimer, null);
            if (timer != null) timer.Dispose();
#endif
            BrokerServer active = server; server = null;
            if (active != null) active.Dispose();
        }
        protected override void OnShutdown()
        {
            StopServer();
            base.OnShutdown();
        }
        private static void Main() { Run(new HardwareBrokerService()); }
    }
}
