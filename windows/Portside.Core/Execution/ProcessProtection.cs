using System.Diagnostics;
using Portside.Core.Models;
using Portside.Core.Store;
using Portside.Core.Telemetry;

namespace Portside.Core.Execution;

public sealed record ActivityEntry(
    LocalProcess Process,
    bool HasMainWindow,
    string WindowTitle,
    Service? Service,
    string Origin,
    IReadOnlyList<int> Ports,
    bool Development,
    string? Protection)
{
    public ProcessKey Id => new(Process);
    public string Name => !string.IsNullOrEmpty(WindowTitle) ? WindowTitle : Process.Name;
    public string Folder => Service.AbbreviateHome(Process.Cwd);
    public string PortList => string.Join(", ", Ports);
    public string ActionLabel => Service is not null ? "Stop service" : (HasMainWindow ? "Close" : "Stop");
}

public static class ProcessProtection
{
    private static readonly HashSet<string> Runtimes = new(StringComparer.OrdinalIgnoreCase)
    {
        "node", "npm", "pnpm", "npx", "yarn", "deno", "bun", "vite", "esbuild", "webpack",
        "next-server", "python", "python3", "uvicorn", "gunicorn", "flask", "ruby", "rails",
        "puma", "php", "go", "java", "cargo", "rustc", "dotnet"
    };

    private static readonly HashSet<string> Shells = new(StringComparer.OrdinalIgnoreCase)
    {
        "cmd", "powershell", "pwsh", "sh", "bash", "zsh", "fish", "nu"
    };

    private static readonly HashSet<string> DevelopmentHosts = new(StringComparer.OrdinalIgnoreCase)
    {
        "windowsterminal", "openconsole", "conhost", "cmd", "powershell", "pwsh",
        "code", "cursor", "devenv", "zed", "fleet", "idea64", "webstorm64", "pycharm64", "rider64", "goland64"
    };

    private static readonly string[] ProtectedNames =
    {
        "security", "secure", "password", "keychain", "vault", "authenticat", "bitwarden", "keepass",
        "malware", "antivirus", "sentinel", "defender", "crowdstrike", "falcon", "sophos", "eset",
        "firewall", "vpn", "network", "tunnel", "proxy", "wireguard", "tailscale", "netbird",
        "zerotier", "cloudflare", "forti", "zscaler", "cisco", "globalprotect", "wireshark",
        "adguard", "anydesk", "teamviewer", "remotedesktop", "svchost", "csrss", "lsass", "wininit", "explorer"
    };

    public static IReadOnlyList<ActivityEntry> BuildEntries(ServiceStore store)
    {
        var processes = store.VisibleProcesses.ToDictionary(p => p.Pid);

        var windowByPid = new Dictionary<int, string>();
        foreach (var proc in Process.GetProcesses())
        {
            try
            {
                if (processes.TryGetValue(proc.Id, out var lp) && proc.MainWindowHandle != IntPtr.Zero)
                {
                    var title = proc.MainWindowTitle;
                    if (!string.IsNullOrWhiteSpace(title))
                        windowByPid[proc.Id] = title;
                }
            }
            catch { }
            finally { proc.Dispose(); }
        }

        var serviceByKey = new Dictionary<ProcessKey, Service>();
        foreach (var s in store.Services)
        {
            foreach (var p in store.Status(s).ProcessList)
                serviceByKey[new ProcessKey(p)] = s;
        }

        var portsByKey = new Dictionary<ProcessKey, List<int>>();
        foreach (var binding in store.Ports)
        {
            foreach (var key in binding.Keys)
            {
                if (!portsByKey.TryGetValue(key, out var list))
                {
                    list = new List<int>();
                    portsByKey[key] = list;
                }
                list.Add(binding.Port);
            }
        }

        var entries = new List<ActivityEntry>(processes.Count);
        foreach (var p in processes.Values)
        {
            var key = new ProcessKey(p);
            bool hasWindow = windowByPid.TryGetValue(p.Pid, out var windowTitle);
            serviceByKey.TryGetValue(key, out var service);

            var chain = new List<LocalProcess>();
            var seen = new HashSet<int> { p.Pid };
            int parentPid = p.ParentPid;
            while (processes.TryGetValue(parentPid, out var ancestor) && seen.Add(parentPid))
            {
                chain.Add(ancestor);
                if (windowByPid.ContainsKey(parentPid)) break;
                parentPid = ancestor.ParentPid;
            }

            var host = chain.LastOrDefault(a => windowByPid.ContainsKey(a.Pid)) ?? chain.LastOrDefault();
            var shell = chain.FirstOrDefault(a => Shells.Contains(Path.GetFileNameWithoutExtension(a.Name)));
            var baseName = Path.GetFileNameWithoutExtension(p.Name).ToLowerInvariant();
            bool isDev = service is not null || Runtimes.Contains(baseName) || baseName.StartsWith("python3.", StringComparison.Ordinal);

            string? source = host is not null && windowByPid.TryGetValue(host.Pid, out var hostTitle)
                ? hostTitle
                : (shell is not null ? "Terminal" : null);

            var origin = new List<string>();
            if (service is not null) origin.Add(service.Name);
            if (!string.IsNullOrEmpty(source)) origin.Add(source);
            if (chain.Count > 0 && !origin.Contains(chain[0].Name)) origin.Add(chain[0].Name);
            if (origin.Count == 0) origin.Add(hasWindow ? "Application" : $"Parent PID {p.ParentPid}");

            string? reason = EvaluateProtection(p, hasWindow, service, isDev, host, shell);
            portsByKey.TryGetValue(key, out var ports);

            entries.Add(new ActivityEntry(
                p,
                hasWindow,
                windowTitle ?? string.Empty,
                service,
                string.Join(" · ", origin),
                ports ?? (IReadOnlyList<int>)Array.Empty<int>(),
                isDev,
                reason));
        }

        return entries;
    }

    private static string? EvaluateProtection(
        LocalProcess p,
        bool hasWindow,
        Service? service,
        bool isDev,
        LocalProcess? host,
        LocalProcess? shell)
    {
        if (p.Pid <= 4 || !string.Equals(p.OwnerSid, WindowsTelemetry.CurrentUserSid, StringComparison.OrdinalIgnoreCase) || p.StartedUtcTicks <= 0)
            return "System process or incomplete process information.";

        if (p.Pid == Environment.ProcessId)
            return "Use Quit Portside in the tray menu.";

        var exeLower = p.ExecutablePath.ToLowerInvariant();
        var nameLower = p.Name.ToLowerInvariant();
        if (exeLower.Contains("\\windows\\") || exeLower.Contains("\\windowsapps\\"))
            return "This system or protected app is managed outside Portside.";

        if (ProtectedNames.Any(token => nameLower.Contains(token) || exeLower.Contains(token)))
            return "Manage security and network tools from their own menus.";

        if (service is not null)
            return null;

        if (hasWindow)
            return null;

        if (!isDev)
            return "Background processes and app helpers are managed by their parent app or Windows.";

        if (string.IsNullOrEmpty(p.Cwd))
            return "A development project folder could not be verified.";

        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var temp = Path.GetTempPath().TrimEnd(Path.DirectorySeparatorChar);
        var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);

        if (Binding.PathsEqual(p.Cwd, home)
            || p.Cwd.StartsWith(appData, StringComparison.OrdinalIgnoreCase)
            || p.Cwd.StartsWith(localAppData, StringComparison.OrdinalIgnoreCase))
        {
            return "A development project folder could not be verified.";
        }

        bool validLocation = p.Cwd.StartsWith(home + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)
                             || p.Cwd.StartsWith(temp, StringComparison.OrdinalIgnoreCase)
                             || Path.IsPathFullyQualified(p.Cwd);
        if (!validLocation)
            return "A development project folder could not be verified.";

        if (host is not null)
        {
            var hostBase = Path.GetFileNameWithoutExtension(host.Name);
            if (!DevelopmentHosts.Contains(hostBase) && shell is null)
                return "Manage this helper from its parent app.";
        }
        else if (shell is null)
        {
            return "No terminal or editor could be verified for this process.";
        }

        return null;
    }
}
