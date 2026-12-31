using Portside.Core.Telemetry;

namespace Portside.Core.Models;

public readonly record struct ProcessKey(int Pid, long StartedUtcTicks)
{
    public ProcessKey(LocalProcess process) : this(process.Pid, process.StartedUtcTicks) { }
}

public sealed record LocalProcess(
    int Pid,
    int ParentPid,
    string OwnerSid,
    string Name,
    string ExecutablePath,
    string Cwd,
    long StartedUtcTicks,
    ulong Memory,
    double Cpu);

public sealed record LocalListener(int Pid, int Port, string Address);

public sealed class Binding
{
    private static readonly HashSet<string> AllowedDevExecutables = new(StringComparer.OrdinalIgnoreCase)
    {
        "node", "python", "python3", "flask", "ruby", "php", "java", "uvicorn", "gunicorn",
        "deno", "bun", "vite", "go", "next-server", "cargo", "dotnet", "puma", "rails",
        "http-server", "webpack", "npm", "pnpm", "yarn", "npx"
    };

    public int Port { get; }
    public IReadOnlyList<string> Addresses { get; }
    public IReadOnlyList<LocalProcess> Owners { get; }
    public bool Unknown { get; }
    public IReadOnlyList<LocalProcess> Family { get; }

    public Binding(
        int port,
        IReadOnlyList<string> addresses,
        IReadOnlyList<LocalProcess> owners,
        bool unknown,
        IReadOnlyList<LocalProcess> family)
    {
        Port = port;
        Addresses = addresses;
        Owners = owners;
        Unknown = unknown;
        Family = family;
    }

    public string Name => Owners.FirstOrDefault()?.Name ?? "Unknown process";
    public string Pids => string.Join(", ", Owners.Select(o => o.Pid));
    public HashSet<ProcessKey> Keys => Owners.Select(o => new ProcessKey(o)).ToHashSet();
    public Uri Url => new($"http://localhost:{Port}");
    public string Folder => Owners.FirstOrDefault()?.Cwd ?? string.Empty;

    public bool IsDevelopment
    {
        get
        {
            if (Unknown || Owners.Count == 0 || string.IsNullOrEmpty(Folder))
                return false;

            var root = Path.GetPathRoot(Folder);
            if (string.Equals(Folder, root, StringComparison.OrdinalIgnoreCase))
                return false;

            var currentSid = WindowsTelemetry.CurrentUserSid;
            return Owners.All(p =>
            {
                var baseName = Path.GetFileNameWithoutExtension(p.Name).ToLowerInvariant();
                return string.Equals(p.OwnerSid, currentSid, StringComparison.OrdinalIgnoreCase)
                       && PathsEqual(p.Cwd, Folder)
                       && p.StartedUtcTicks > 0
                       && p.Pid > 4
                       && (AllowedDevExecutables.Contains(baseName) || baseName.StartsWith("python3.", StringComparison.Ordinal));
            });
        }
    }

    public bool Matches(Service service)
    {
        if (!IsDevelopment || service.Port != Port)
            return false;
        return PathsEqual(Folder, service.Folder);
    }

    public static bool PathsEqual(string a, string b)
    {
        if (string.IsNullOrEmpty(a) || string.IsNullOrEmpty(b))
            return false;
        try
        {
            var na = Path.GetFullPath(a).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            var nb = Path.GetFullPath(b).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            return string.Equals(na, nb, StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return string.Equals(a, b, StringComparison.OrdinalIgnoreCase);
        }
    }
}

public sealed class SystemSnapshot
{
    private static readonly HashSet<string> WrapperNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "npm", "pnpm", "node", "npx", "yarn", "umi", "vite", "python", "python3", "flask", "bun", "deno"
    };

    private static readonly HashSet<string> ShellNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "cmd", "powershell", "pwsh", "sh", "bash", "zsh"
    };

    public IReadOnlyDictionary<int, LocalProcess> Processes { get; }
    public IReadOnlyList<LocalListener> Listeners { get; }
    public string Pressure { get; }
    public ulong SwapBytes { get; }
    public string? Error { get; }

    public SystemSnapshot(
        IReadOnlyDictionary<int, LocalProcess> processes,
        IReadOnlyList<LocalListener> listeners,
        string pressure,
        ulong swapBytes,
        string? error)
    {
        Processes = processes;
        Listeners = listeners;
        Pressure = pressure;
        SwapBytes = swapBytes;
        Error = error;
    }

    public IReadOnlyList<Binding> Bindings()
    {
        var currentSid = WindowsTelemetry.CurrentUserSid;
        var currentPid = Environment.ProcessId;
        var result = new List<Binding>();

        foreach (var group in Listeners.GroupBy(l => l.Port).OrderBy(g => g.Key))
        {
            var pids = group.Select(l => l.Pid).Distinct().ToHashSet();
            var owners = pids
                .Where(pid => Processes.ContainsKey(pid))
                .Select(pid => Processes[pid])
                .OrderBy(p => p.Pid)
                .ToList();

            var family = new List<LocalProcess>(owners);
            var familyPids = owners.Select(o => o.Pid).ToHashSet();

            foreach (var p in owners)
            {
                if (p.Pid <= 4 || p.Pid == currentPid || !string.Equals(p.OwnerSid, currentSid, StringComparison.OrdinalIgnoreCase) || string.IsNullOrEmpty(p.Cwd))
                    continue;

                var chain = p;
                var seen = new HashSet<int> { p.Pid };
                while (Processes.TryGetValue(chain.ParentPid, out var parent)
                       && parent.Pid > 4
                       && parent.Pid != currentPid
                       && string.Equals(parent.OwnerSid, currentSid, StringComparison.OrdinalIgnoreCase)
                       && Binding.PathsEqual(parent.Cwd, p.Cwd)
                       && parent.StartedUtcTicks > 0
                       && seen.Add(parent.Pid))
                {
                    var baseName = Path.GetFileNameWithoutExtension(parent.Name);
                    if (WrapperNames.Contains(baseName))
                    {
                        if (familyPids.Add(parent.Pid))
                            family.Add(parent);
                    }
                    else if (!ShellNames.Contains(baseName))
                    {
                        break;
                    }
                    chain = parent;
                }

                // Include esbuild child helpers in the same folder
                foreach (var m in Processes.Values)
                {
                    if (string.Equals(m.OwnerSid, currentSid, StringComparison.OrdinalIgnoreCase)
                        && Binding.PathsEqual(m.Cwd, p.Cwd)
                        && Path.GetFileNameWithoutExtension(m.Name).Equals("esbuild", StringComparison.OrdinalIgnoreCase)
                        && seen.Contains(m.ParentPid)
                        && familyPids.Add(m.Pid))
                    {
                        family.Add(m);
                    }
                }
            }

            var addresses = group.Select(l => l.Address).Distinct().OrderBy(a => a, StringComparer.Ordinal).ToList();
            result.Add(new Binding(group.Key, addresses, owners, pids.Count != owners.Count, family));
        }

        return result;
    }

    public IReadOnlyList<LocalProcess> Descendants(int rootPid)
    {
        var currentSid = WindowsTelemetry.CurrentUserSid;
        var children = Processes.Values
            .GroupBy(p => p.ParentPid)
            .ToDictionary(g => g.Key, g => g.ToList());

        var seen = new HashSet<int> { rootPid };
        var queue = new Stack<int>();
        queue.Push(rootPid);

        while (queue.Count > 0)
        {
            var parent = queue.Pop();
            if (!children.TryGetValue(parent, out var list)) continue;
            foreach (var child in list)
            {
                if (string.Equals(child.OwnerSid, currentSid, StringComparison.OrdinalIgnoreCase) && seen.Add(child.Pid))
                    queue.Push(child.Pid);
            }
        }

        return seen.Where(pid => Processes.ContainsKey(pid)).Select(pid => Processes[pid]).ToList();
    }
}
