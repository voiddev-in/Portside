using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.RegularExpressions;
using Portside.Core.Execution;
using Portside.Core.Models;
using Portside.Core.Telemetry;

namespace Portside.Core.Store;

public sealed partial class ServiceStore : INotifyPropertyChanged, IDisposable
{
    public static string DefaultConfigPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        "Portside",
        "services.json");

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };

    private readonly string _filePath;
    private readonly SynchronizationContext _sync;
    private readonly Dictionary<Guid, ServiceJob> _jobs = new();
    private readonly Dictionary<Guid, Guid> _pending = new();
    private readonly Dictionary<Guid, DateTimeOffset> _started = new();
    private readonly Dictionary<int, DateTimeOffset> _stopping = new();
    private readonly Dictionary<int, Service> _restartWhenFree = new();
    private readonly HashSet<Guid> _failures = new();
    private readonly HashSet<Guid> _stopRequested = new();

    private SystemSnapshot? _snapshot;
    private CancellationTokenSource? _timerCts;
    private bool _scanning;
    private bool _configCorrupt;
    private string? _readError;
    private int _nextEvent;

    public event PropertyChangedEventHandler? PropertyChanged;
    public event Action? StartupRefreshRequested;
    public event Func<string, string, string, bool>? ConfirmationRequested;

    public IReadOnlyList<Service> Services { get; private set; } = Array.Empty<Service>();
    public IReadOnlyList<Binding> Ports { get; private set; } = Array.Empty<Binding>();
    public IReadOnlyDictionary<Guid, ServiceInfo> Info { get; private set; } = new Dictionary<Guid, ServiceInfo>();
    public IReadOnlyDictionary<Guid, string> Logs { get; private set; } = new Dictionary<Guid, string>();
    public IReadOnlyList<LocalProcess> VisibleProcesses { get; private set; } = Array.Empty<LocalProcess>();
    public IReadOnlyList<ProjectLine> Events { get; private set; } = Array.Empty<ProjectLine>();

    public string Pressure { get; private set; } = "Checking";
    public ulong Swap { get; private set; }
    public DateTimeOffset? LastUpdate { get; private set; }

    private AppSection _page = AppSection.Services;
    public AppSection Page
    {
        get => _page;
        set
        {
            if (_page == value) return;
            _page = value;
            Query = string.Empty;
            Selected = InSection.FirstOrDefault()?.Id;
            ShowProjectLogs = false;
            ExpandLogs = false;
            InspectorTab = 0;
            Notify();
            Notify(nameof(InSection));
            Notify(nameof(Filtered));
            Notify(nameof(Active));
            Notify(nameof(CanStartProject));
            Notify(nameof(CanStopProject));
        }
    }

    private bool _showProjectLogs;
    public bool ShowProjectLogs
    {
        get => _showProjectLogs;
        set { if (_showProjectLogs != value) { _showProjectLogs = value; Notify(); } }
    }

    private bool _expandLogs;
    public bool ExpandLogs
    {
        get => _expandLogs;
        set { if (_expandLogs != value) { _expandLogs = value; Notify(); } }
    }

    private int _inspectorTab;
    public int InspectorTab
    {
        get => _inspectorTab;
        set { if (_inspectorTab != value) { _inspectorTab = value; Notify(); } }
    }

    private Guid? _selected;
    public Guid? Selected
    {
        get => _selected;
        set
        {
            if (_selected != value)
            {
                _selected = value;
                Notify();
                Notify(nameof(Active));
            }
        }
    }

    private string _query = string.Empty;
    public string Query
    {
        get => _query;
        set
        {
            if (_query != value)
            {
                _query = value;
                Notify();
                Notify(nameof(Filtered));
                Notify(nameof(FilteredPorts));
                Notify(nameof(Active));
            }
        }
    }

    private string? _issue;
    public string? Issue
    {
        get => _issue;
        set { if (_issue != value) { _issue = value; Notify(); } }
    }

    public bool IsQuitting { get; set; }

    public ServiceStore(string? filePath = null, SynchronizationContext? syncContext = null)
    {
        _filePath = filePath ?? DefaultConfigPath;
        _sync = syncContext ?? SynchronizationContext.Current ?? new SynchronizationContext();

        try
        {
            if (File.Exists(_filePath))
            {
                var json = File.ReadAllText(_filePath);
                var values = JsonSerializer.Deserialize<List<Service>>(json, JsonOptions) ?? new List<Service>();
                if (values.Select(v => v.Id).Distinct().Count() != values.Count
                    || values.Select(v => v.Port).Distinct().Count() != values.Count
                    || values.Any(v => v.Port is < 1 or > 65535))
                {
                    throw new PortsideException("Check for duplicate IDs, duplicate ports or invalid port numbers.");
                }
                Services = values;
            }
        }
        catch (Exception ex)
        {
            _configCorrupt = true;
            _issue = $"Couldn’t read {Path.GetFileName(_filePath)}. Your settings have been preserved. {ex.Message}";
        }

        _selected = Services.FirstOrDefault()?.Id;
    }

    public void Begin()
    {
        Refresh();
        _timerCts?.Cancel();
        _timerCts = new CancellationTokenSource();
        var token = _timerCts.Token;
        _ = Task.Run(async () =>
        {
            using var timer = new PeriodicTimer(TimeSpan.FromSeconds(4));
            while (await timer.WaitForNextTickAsync(token).ConfigureAwait(false))
                _sync.Post(_ => Refresh(), null);
        }, token);
    }

    public IReadOnlyList<string> Projects => Services.Select(s => s.Project).Distinct(StringComparer.Ordinal).OrderBy(p => p, StringComparer.Ordinal).ToList();

    public IReadOnlyList<Service> InSection =>
        Page.Kind == AppSectionKind.Project
            ? Services.Where(s => string.Equals(s.Project, Page.ProjectName, StringComparison.Ordinal)).ToList()
            : Services;

    public IReadOnlyList<Service> Filtered =>
        InSection.Where(s => string.IsNullOrEmpty(Query)
            || $"{s.Name} {s.Project} {s.Port} {s.Runtime} {Status(s).State.DisplayName()}".Contains(Query, StringComparison.OrdinalIgnoreCase)).ToList();

    public IReadOnlyList<Binding> FilteredPorts =>
        Ports.Where(b => string.IsNullOrEmpty(Query)
            || $"{b.Port} {b.Pids} {b.Name} {string.Join(" ", b.Addresses)} {ServiceFor(b)?.Name ?? ""}".Contains(Query, StringComparison.OrdinalIgnoreCase)).ToList();

    public Service? Active => Filtered.FirstOrDefault(s => s.Id == Selected) ?? Filtered.FirstOrDefault();
    public IReadOnlyList<Service> Running => Services.Where(s => Status(s).State == ServiceState.Running).ToList();
    public int ManagedCount => _jobs.Count + _pending.Count;
    public bool Owns(Service s) => _jobs.ContainsKey(s.Id) || _pending.ContainsKey(s.Id);
    public ServiceInfo Status(Service s) => Info.TryGetValue(s.Id, out var val) ? val : new ServiceInfo(ServiceState.Checking);

    public Service? ServiceFor(Binding b) =>
        Services.FirstOrDefault(s => s.Port == b.Port && (b.Matches(s) || (Owns(s) && Status(s).State == ServiceState.Running)));

    public bool CanStartProject => InSection.Any(s => Status(s).State is ServiceState.Stopped or ServiceState.Failed);
    public bool CanStopProject => InSection.Any(s => Owns(s) || Status(s).State == ServiceState.Running);

    public void ManualRefresh()
    {
        Refresh();
        StartupRefreshRequested?.Invoke();
    }

    public void Refresh()
    {
        if (_scanning) return;
        _scanning = true;
        _ = Task.Run(() =>
        {
            var sample = WindowsTelemetry.Sample();
            _sync.Post(_ =>
            {
                _scanning = false;
                Receive(sample);
            }, null);
        });
    }

    private void Receive(SystemSnapshot sample)
    {
        _snapshot = sample;
        var sid = WindowsTelemetry.CurrentUserSid;
        VisibleProcesses = sample.Processes.Values
            .Where(p => string.Equals(p.OwnerSid, sid, StringComparison.OrdinalIgnoreCase) && p.Pid > 4)
            .ToList();
        Ports = sample.Bindings();
        Pressure = sample.Pressure;
        Swap = sample.SwapBytes;
        LastUpdate = DateTimeOffset.Now;

        if (sample.Error is not null && sample.Error != _readError)
            Issue = sample.Error;
        _readError = sample.Error;

        var restarting = new List<Service>();
        foreach (var (port, date) in _stopping.ToList())
        {
            if (!Ports.Any(b => b.Port == port) && !Services.Any(s => s.Port == port && Owns(s)))
            {
                _stopping.Remove(port);
                if (_restartWhenFree.Remove(port, out var svc))
                    restarting.Add(svc);
            }
            else if (DateTimeOffset.UtcNow - date > TimeSpan.FromSeconds(9))
            {
                _stopping.Remove(port);
                _restartWhenFree.Remove(port);
                Issue = $"Port {port} is still busy. Inspect the process or its terminal. No forced stop was sent.";
            }
        }

        Recompute();
        Notify(nameof(VisibleProcesses));
        Notify(nameof(Ports));
        Notify(nameof(FilteredPorts));
        Notify(nameof(Pressure));
        Notify(nameof(Swap));
        Notify(nameof(LastUpdate));

        foreach (var s in restarting)
        {
            if (!IsQuitting && Services.Contains(s) && sample.Error is null)
                Start(s);
        }
    }

    private void Recompute()
    {
        var next = new Dictionary<Guid, ServiceInfo>();
        foreach (var s in Services)
        {
            var port = Ports.FirstOrDefault(b => b.Port == s.Port);
            _jobs.TryGetValue(s.Id, out var job);

            if (_stopping.ContainsKey(s.Port))
            {
                next[s.Id] = new ServiceInfo(ServiceState.Stopping);
            }
            else if (_pending.ContainsKey(s.Id))
            {
                next[s.Id] = new ServiceInfo(ServiceState.Starting);
            }
            else if (job is not null)
            {
                var members = _snapshot?.Descendants(job.Pid) ?? Array.Empty<LocalProcess>();
                var memberPids = members.Select(m => m.Pid).ToHashSet();
                bool owned = port?.Owners.Any(o => memberPids.Contains(o.Pid)) ?? false;
                bool overdue = _started.TryGetValue(s.Id, out var startTime) && DateTimeOffset.UtcNow - startTime > TimeSpan.FromSeconds(45);
                next[s.Id] = new ServiceInfo(owned ? ServiceState.Running : (overdue ? ServiceState.Waiting : ServiceState.Starting), members);
            }
            else if (_snapshot is null || _readError is not null)
            {
                next[s.Id] = new ServiceInfo(ServiceState.Checking);
            }
            else if (port is not null)
            {
                next[s.Id] = port.Matches(s)
                    ? new ServiceInfo(ServiceState.Running, port.Family, port)
                    : new ServiceInfo(ServiceState.Blocked);
            }
            else
            {
                next[s.Id] = new ServiceInfo(_failures.Contains(s.Id) ? ServiceState.Failed : ServiceState.Stopped);
            }
        }

        Info = next;
        Notify(nameof(Info));
        Notify(nameof(Running));
        Notify(nameof(ManagedCount));
        Notify(nameof(CanStartProject));
        Notify(nameof(CanStopProject));
        Notify(nameof(Filtered));
        Notify(nameof(Active));
    }

    public Service CreateDraft(Binding? binding = null)
    {
        var project = Page.Kind == AppSectionKind.Project ? (Page.ProjectName ?? "Local") : "Local";
        var name = binding is not null
            ? (string.IsNullOrEmpty(binding.Folder) ? binding.Name : Path.GetFileName(binding.Folder))
            : string.Empty;
        return new Service
        {
            Name = name,
            Project = project,
            Folder = binding?.Folder ?? string.Empty,
            Command = string.Empty,
            Port = binding?.Port ?? 0
        };
    }

    private void Persist(List<Service> values)
    {
        if (_configCorrupt)
            throw new PortsideException("Repair your existing services.json and reopen Portside before saving.");

        var dir = Path.GetDirectoryName(_filePath)!;
        Directory.CreateDirectory(dir);
        var tmp = _filePath + ".tmp";
        var json = JsonSerializer.Serialize(values, JsonOptions);
        File.WriteAllText(tmp, json);
        File.Move(tmp, _filePath, overwrite: true);

        Services = values;
        Recompute();
        Notify(nameof(Services));
        Notify(nameof(Projects));
        Notify(nameof(InSection));
    }

    public void Save(Service draft)
    {
        if (Owns(draft))
            throw new PortsideException("Stop the service before editing it.");

        var s = draft.Validated(Services);
        var values = Services.ToList();
        int index = values.FindIndex(x => x.Id == s.Id);
        if (index >= 0) values[index] = s;
        else values.Add(s);

        Persist(values);
        _failures.Remove(s.Id);
        Clear(s);
        Page = Page.Kind == AppSectionKind.Project ? AppSection.Project(s.Project) : AppSection.Services;
        Selected = s.Id;
        Refresh();
    }

    public void Remove(Service s)
    {
        if (Owns(s)) return;
        if (ConfirmationRequested is not null && !ConfirmationRequested($"Remove {s.Name}?", "Only the saved shortcut will be removed. Files and running processes will stay untouched.", "Remove"))
            return;

        try
        {
            Persist(Services.Where(x => x.Id != s.Id).ToList());
            Clear(s);
            _failures.Remove(s.Id);
            if (InSection.Count == 0) Page = AppSection.Services;
            Selected = InSection.FirstOrDefault()?.Id;
        }
        catch (Exception ex)
        {
            Issue = ex.Message;
        }
    }

    public void Start(Service s)
    {
        if (IsQuitting || Owns(s) || !Services.Contains(s)) return;
        var state = Status(s).State;
        if (state is not (ServiceState.Stopped or ServiceState.Failed)) return;

        var request = Guid.NewGuid();
        _pending[s.Id] = request;
        _failures.Remove(s.Id);
        SetLog(s.Id, string.Empty);
        Append($"Starting on port {s.Port}…\n", s.Id);
        Recompute();

        _ = Task.Run(() =>
        {
            var fresh = WindowsTelemetry.Sample();
            bool unavailable = fresh.Listeners.Any(l => l.Port == s.Port) || WindowsTelemetry.PortUnavailable(s.Port);
            _sync.Post(_ =>
            {
                Receive(fresh);
                if (!_pending.TryGetValue(s.Id, out var current) || current != request) return;
                _pending.Remove(s.Id);

                if (IsQuitting) { Recompute(); return; }
                if (fresh.Error is not null) { Fail(s, fresh.Error); return; }
                if (unavailable) { Fail(s, $"Port {s.Port} is already in use. Check Listening ports or choose another port."); return; }

                Launch(s);
            }, null);
        });
    }

    private void Launch(Service s)
    {
        try
        {
            _started[s.Id] = DateTimeOffset.UtcNow;
            var job = new ServiceJob(
                s.Folder,
                s.Command,
                chunk => Append(chunk, s.Id),
                code =>
                {
                    if (_jobs.Remove(s.Id, out var finishedJob))
                        finishedJob.Dispose();
                    _started.Remove(s.Id);
                    bool stopped = _stopRequested.Remove(s.Id);
                    if (!stopped && code != 0) _failures.Add(s.Id);
                    Append(stopped ? "\nStopped.\n" : $"\nCommand exited with status {code}.\n", s.Id);
                    Recompute();
                    Refresh();
                },
                _sync);

            _jobs[s.Id] = job;
        }
        catch (Exception ex)
        {
            Fail(s, ex.Message);
        }

        Recompute();
        _ = Task.Delay(550).ContinueWith(_ => _sync.Post(_ => Refresh(), null), TaskScheduler.Default);
    }

    public void Stop(Service s)
    {
        if (_jobs.TryGetValue(s.Id, out var job))
        {
            _stopping[s.Port] = DateTimeOffset.UtcNow;
            _stopRequested.Add(s.Id);
            job.Stop();
            Recompute();
        }
        else if (_pending.Remove(s.Id))
        {
            Append("Start cancelled.\n", s.Id);
            Recompute();
        }
        else if (Status(s).External is { } external)
        {
            StopExternal(external);
        }
    }

    public void StartProject()
    {
        if (Page.Kind != AppSectionKind.Project) return;
        ShowProjectLogs = true;
        foreach (var service in InSection)
            Start(service);
    }

    public void StopProject()
    {
        if (Page.Kind != AppSectionKind.Project) return;
        var targets = InSection.Where(s => Owns(s) || Status(s).External is not null).ToList();
        var external = targets.Select(s => Status(s).External).Where(b => b is not null).Cast<Binding>().ToList();
        var owned = targets.Where(s => _jobs.ContainsKey(s.Id)).Select(s => (s, _jobs[s.Id].Pid)).ToList();

        foreach (var s in targets.Where(s => _pending.ContainsKey(s.Id)))
            Stop(s);

        foreach (var (s, pid) in owned)
        {
            if (_jobs.TryGetValue(s.Id, out var job) && job.Pid == pid)
                Stop(s);
        }

        foreach (var b in external)
            StopExternal(b);
    }

    public void Inspect(Service service, bool logs = false)
    {
        Selected = service.Id;
        ShowProjectLogs = false;
        ExpandLogs = false;
        InspectorTab = logs ? 1 : 0;
    }

    public void RestartHere(Service s)
    {
        var b = Status(s).External;
        if (b is null || !b.Matches(s) || !Services.Contains(s) || _stopping.ContainsKey(b.Port)) return;

        var message = $"This interrupts the existing server on port {s.Port}. Once the port is free, Portside will run the saved command and show new output. Previous logs stay in the original terminal.\n\n{s.ShortFolder}\n{s.Command}";
        if (ConfirmationRequested is not null && !ConfirmationRequested($"Restart {s.Name} in Portside?", message, "Restart here"))
            return;

        _restartWhenFree[b.Port] = s;
        StopExternal(b);
    }

    public void StopExternal(Binding b)
    {
        if (!b.IsDevelopment || _stopping.ContainsKey(b.Port)) return;
        _stopping[b.Port] = DateTimeOffset.UtcNow;
        Recompute();

        _ = Task.Run(() =>
        {
            try
            {
                ExternalStop.Perform(b, WindowsTelemetry.Sample());
            }
            catch (Exception ex)
            {
                _sync.Post(_ =>
                {
                    _stopping.Remove(b.Port);
                    _restartWhenFree.Remove(b.Port);
                    Issue = ex.Message;
                    Recompute();
                }, null);
            }

            Thread.Sleep(700);
            _sync.Post(_ => Refresh(), null);
        });
    }

    public void StopManaged()
    {
        foreach (var s in Services.Where(s => _jobs.ContainsKey(s.Id)).ToList())
            Stop(s);
    }

    private void Append(string chunk, Guid id)
    {
        var plain = AnsiRegex().Replace(chunk, string.Empty).Replace("\r", string.Empty);
        var existing = Logs.TryGetValue(id, out var prev) ? prev : string.Empty;
        var combined = existing + plain;
        if (combined.Length > 32000) combined = combined[^32000..];
        SetLog(id, combined);

        if (string.IsNullOrEmpty(plain)) return;
        var rows = Events.ToList();
        var tail = plain.Length > 32000 ? plain[^32000..] : plain;
        var parts = tail.Split('\n');
        var startIdx = Math.Max(0, parts.Length - 800);
        var now = DateTimeOffset.Now;

        for (int i = startIdx; i < parts.Length; i++)
        {
            bool done = i < parts.Length - 1;
            if (string.IsNullOrEmpty(parts[i]) && !done) continue;

            if (i == startIdx)
            {
                int idx = rows.FindLastIndex(r => r.ServiceId == id && !r.Complete);
                if (idx >= 0)
                {
                    var text = rows[idx].Text + parts[i];
                    if (text.Length > 2048) text = text[^2048..];
                    rows[idx] = rows[idx] with { Text = text, Complete = done };
                    continue;
                }
            }

            if (!string.IsNullOrEmpty(parts[i]))
            {
                _nextEvent++;
                var lineText = parts[i].Length > 2048 ? parts[i][..2048] : parts[i];
                rows.Add(new ProjectLine(_nextEvent, id, now, lineText, done));
            }
        }

        if (rows.Count > 800)
            rows.RemoveRange(0, rows.Count - 800);
        Events = rows;
        Notify(nameof(Events));
    }

    private void SetLog(Guid id, string content)
    {
        var dict = new Dictionary<Guid, string>(Logs) { [id] = content };
        Logs = dict;
        Notify(nameof(Logs));
    }

    public void Clear(Service s)
    {
        var dict = new Dictionary<Guid, string>(Logs);
        dict.Remove(s.Id);
        Logs = dict;
        Events = Events.Where(e => e.ServiceId != s.Id).ToList();
        Notify(nameof(Logs));
        Notify(nameof(Events));
    }

    public void ClearProject()
    {
        if (Page.Kind != AppSectionKind.Project) return;
        foreach (var s in InSection) Clear(s);
    }

    private void Fail(Service s, string reason)
    {
        _failures.Add(s.Id);
        Append(reason + "\n", s.Id);
        Issue = reason;
        Recompute();
    }

    private void Notify([CallerMemberName] string? name = null) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    public void Dispose()
    {
        _timerCts?.Cancel();
        _timerCts?.Dispose();
        StopManaged();
        foreach (var job in _jobs.Values) job.Dispose();
        _jobs.Clear();
    }

    [GeneratedRegex(@"\u001B\[[0-?]*[ -/]*[@-~]")]
    private static partial Regex AnsiRegex();
}
