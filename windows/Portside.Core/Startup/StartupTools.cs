using System.ServiceProcess;
using System.Text.RegularExpressions;
using Microsoft.Win32;
using Portside.Core.Models;

namespace Portside.Core.Startup;

public enum StartupSourceKind
{
    WindowsService,
    RegistryRun
}

public sealed record StartupItem(
    string Name,
    string ServiceKey,
    StartupSourceKind Source,
    bool AtLogin,
    bool Running)
{
    public string Id => (Source == StartupSourceKind.WindowsService ? "svc." : "run.") + ServiceKey;
    public string Provider => Source == StartupSourceKind.WindowsService ? "Windows Service" : "User Startup";
}

public enum StartupAction
{
    Run,
    Stop,
    Manual,
    Login
}

public static partial class StartupTools
{
    private static readonly string[] SupportedServicePrefixes =
    {
        "postgresql", "mongodb", "redis", "valkey", "mysql", "mariadb", "nginx",
        "httpd", "caddy", "ollama", "rabbitmq", "kafka", "opensearch", "elasticsearch",
        "memcached", "minio", "influxdb", "grafana", "prometheus", "clickhouse"
    };

    private static readonly string[] DevRunRuntimes =
    {
        "node", "npm", "pnpm", "pm2", "yarn", "bun", "deno", "python", "python3"
    };

    public static bool SupportsService(string name)
    {
        if (string.IsNullOrWhiteSpace(name)) return false;
        var lower = name.ToLowerInvariant();
        if (!SafeNameRegex().IsMatch(lower)) return false;
        return SupportedServicePrefixes.Any(prefix => lower == prefix || lower.StartsWith(prefix + "-", StringComparison.Ordinal) || lower.StartsWith(prefix + "@", StringComparison.Ordinal) || lower.StartsWith(prefix + "_", StringComparison.Ordinal));
    }

    public static IReadOnlyList<StartupItem> Discover()
    {
        var items = new List<StartupItem>();
        items.AddRange(DiscoverRegistryRunItems());
        items.AddRange(DiscoverWindowsServices());
        return items.OrderBy(i => i.Name, StringComparer.OrdinalIgnoreCase).ToList();
    }

    private static IEnumerable<StartupItem> DiscoverWindowsServices()
    {
        ServiceController[] services;
        try
        {
            services = ServiceController.GetServices();
        }
        catch
        {
            yield break;
        }

        foreach (var svc in services)
        {
            using (svc)
            {
                if (!SupportsService(svc.ServiceName) && !SupportsService(svc.DisplayName))
                    continue;

                bool running = svc.Status is ServiceControllerStatus.Running or ServiceControllerStatus.StartPending;
                bool atLogin = false;
                try
                {
                    atLogin = svc.StartType == ServiceStartMode.Automatic;
                }
                catch { }

                yield return new StartupItem(
                    string.IsNullOrWhiteSpace(svc.DisplayName) ? svc.ServiceName : svc.DisplayName,
                    svc.ServiceName,
                    StartupSourceKind.WindowsService,
                    atLogin,
                    running);
            }
        }
    }

    private static IEnumerable<StartupItem> DiscoverRegistryRunItems()
    {
        const string runSubKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        const string approvedSubKey = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";

        using var runKey = Registry.CurrentUser.OpenSubKey(runSubKey, writable: false);
        if (runKey is null) yield break;

        using var approvedKey = Registry.CurrentUser.OpenSubKey(approvedSubKey, writable: false);

        foreach (var valueName in runKey.GetValueNames())
        {
            if (runKey.GetValue(valueName) is not string command || string.IsNullOrWhiteSpace(command))
                continue;

            var lower = command.ToLowerInvariant();
            if (!DevRunRuntimes.Any(rt => lower.Contains(rt + ".exe") || lower.Contains("\\" + rt)))
                continue;

            bool enabled = true;
            if (approvedKey?.GetValue(valueName) is byte[] raw && raw.Length >= 1)
                enabled = raw[0] == 0x02;

            yield return new StartupItem(
                valueName,
                valueName,
                StartupSourceKind.RegistryRun,
                enabled,
                false);
        }
    }

    public static void Perform(StartupAction action, StartupItem item)
    {
        if (item.Source == StartupSourceKind.RegistryRun)
        {
            PerformRegistryAction(action, item);
            return;
        }

        using var svc = new ServiceController(item.ServiceKey);
        try
        {
            switch (action)
            {
                case StartupAction.Run:
                    if (svc.Status == ServiceControllerStatus.Stopped)
                    {
                        svc.Start();
                        svc.WaitForStatus(ServiceControllerStatus.Running, TimeSpan.FromSeconds(10));
                    }
                    break;
                case StartupAction.Stop:
                    if (svc.Status == ServiceControllerStatus.Running)
                    {
                        svc.Stop();
                        svc.WaitForStatus(ServiceControllerStatus.Stopped, TimeSpan.FromSeconds(10));
                    }
                    break;
                case StartupAction.Login:
                    SetServiceStartMode(item.ServiceKey, "auto");
                    if (svc.Status == ServiceControllerStatus.Stopped)
                    {
                        svc.Start();
                        svc.WaitForStatus(ServiceControllerStatus.Running, TimeSpan.FromSeconds(10));
                    }
                    break;
                case StartupAction.Manual:
                    SetServiceStartMode(item.ServiceKey, "demand");
                    if (svc.Status == ServiceControllerStatus.Running)
                    {
                        svc.Stop();
                        svc.WaitForStatus(ServiceControllerStatus.Stopped, TimeSpan.FromSeconds(10));
                    }
                    break;
            }
        }
        catch (UnauthorizedAccessException)
        {
            throw new PortsideException($"Administrator privileges are required to modify Windows Service '{item.Name}'.");
        }
        catch (InvalidOperationException ex) when (ex.InnerException is System.ComponentModel.Win32Exception { NativeErrorCode: 5 })
        {
            throw new PortsideException($"Administrator privileges are required to modify Windows Service '{item.Name}'.");
        }
    }

    private static void PerformRegistryAction(StartupAction action, StartupItem item)
    {
        if (action is StartupAction.Run or StartupAction.Stop)
            throw new PortsideException("Add a service with a trusted foreground command to run on demand.");

        const string approvedSubKey = @"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run";
        using var key = Registry.CurrentUser.CreateSubKey(approvedSubKey, writable: true);
        byte[] value = action == StartupAction.Login
            ? new byte[] { 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }
            : new byte[] { 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
        key.SetValue(item.ServiceKey, value, RegistryValueKind.Binary);
    }

    private static void SetServiceStartMode(string serviceName, string mode)
    {
        var psi = new System.Diagnostics.ProcessStartInfo
        {
            FileName = "sc.exe",
            Arguments = $"config \"{serviceName}\" start= {mode}",
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        using var proc = System.Diagnostics.Process.Start(psi)
            ?? throw new PortsideException("Could not invoke sc.exe.");
        proc.WaitForExit(5000);
        if (proc.ExitCode != 0)
            throw new PortsideException($"Administrator privileges are required to change startup mode for '{serviceName}'.");
    }

    [GeneratedRegex(@"^[a-z0-9][a-z0-9._@-]*$")]
    private static partial Regex SafeNameRegex();
}
