using System;
using System.Reflection;
using System.Runtime.InteropServices;
using System.ServiceProcess;

[assembly: AssemblyTitle("Time Card Hardware Broker")]
[assembly: AssemblyDescription("Authorized local access to Time Card hardware")]
[assembly: AssemblyCompany("Ahmad Byagowi")]
[assembly: AssemblyProduct("Time Card Hardware Setup")]
[assembly: AssemblyCopyright("Copyright Ahmad Byagowi and Time Card contributors")]
[assembly: AssemblyVersion("1.53.0.0")]
[assembly: AssemblyFileVersion("1.53.0.0")]
[assembly: ComVisible(false)]
namespace TimeCardControlCenter
{
    internal sealed class HardwareBrokerService : ServiceBase
    {
        private BrokerServer server;
        private HardwareBrokerService()
        { ServiceName = BrokerProtocol.ServiceName; CanShutdown = true; }
        protected override void OnStart(string[] arguments)
        {
            BrokerServer started = new BrokerServer();
            try { started.Start(); server = started; }
            catch { started.Dispose(); throw; }
        }
        protected override void OnStop()
        {
            RequestAdditionalTime(125000);
            StopServer();
        }
        private void StopServer()
        {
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
