namespace Portside.Core.Models;

public enum ServiceState
{
    Running,
    Stopped,
    Starting,
    Stopping,
    Blocked,
    Failed,
    Checking,
    Waiting
}

public static class ServiceStateExtensions
{
    public static string DisplayName(this ServiceState state) => state switch
    {
        ServiceState.Running => "Running",
        ServiceState.Stopped => "Stopped",
        ServiceState.Starting => "Starting",
        ServiceState.Stopping => "Stopping",
        ServiceState.Blocked => "Port in use",
        ServiceState.Failed => "Failed",
        ServiceState.Checking => "Checking",
        ServiceState.Waiting => "No listener",
        _ => state.ToString()
    };
}

public enum AppSectionKind
{
    Services,
    Ports,
    Processes,
    Startup,
    Project
}

public readonly record struct AppSection(AppSectionKind Kind, string? ProjectName = null)
{
    public static AppSection Services => new(AppSectionKind.Services);
    public static AppSection Ports => new(AppSectionKind.Ports);
    public static AppSection Processes => new(AppSectionKind.Processes);
    public static AppSection Startup => new(AppSectionKind.Startup);
    public static AppSection Project(string name) => new(AppSectionKind.Project, name);

    public string Title => Kind switch
    {
        AppSectionKind.Services => "All services",
        AppSectionKind.Ports => "Listening ports",
        AppSectionKind.Processes => "Running processes",
        AppSectionKind.Startup => "Startup",
        AppSectionKind.Project => ProjectName ?? string.Empty,
        _ => string.Empty
    };
}

public sealed record ProjectLine(int Id, Guid ServiceId, DateTimeOffset Time, string Text, bool Complete);

public sealed record ServiceInfo(
    ServiceState State,
    IReadOnlyList<LocalProcess>? Processes = null,
    Binding? External = null)
{
    public IReadOnlyList<LocalProcess> ProcessList { get; } = Processes ?? Array.Empty<LocalProcess>();
    public ulong Memory => ProcessList.Aggregate(0UL, (acc, p) => acc + p.Memory);
    public double Cpu => ProcessList.Aggregate(0.0, (acc, p) => acc + p.Cpu);
}
