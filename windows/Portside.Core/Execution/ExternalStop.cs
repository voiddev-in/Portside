using Portside.Core.Interop;
using Portside.Core.Models;
using Portside.Core.Telemetry;

namespace Portside.Core.Execution;

public static class ExternalStop
{
    public static IReadOnlyList<LocalProcess> Validate(Binding previous, SystemSnapshot fresh)
    {
        if (fresh.Error is not null || !previous.IsDevelopment)
            throw new PortsideException("The listeners changed. Refresh and review the current process before stopping it.");

        var active = fresh.Bindings().FirstOrDefault(b => b.Port == previous.Port);
        if (active is null
            || !active.Keys.SetEquals(previous.Keys)
            || !Binding.PathsEqual(active.Folder, previous.Folder)
            || !active.IsDevelopment
            || !active.Family.Select(p => new ProcessKey(p)).ToHashSet().SetEquals(previous.Family.Select(p => new ProcessKey(p))))
        {
            throw new PortsideException("The listeners changed. Refresh and review the current process before stopping it.");
        }

        var familyPids = active.Family.Select(p => p.Pid).ToHashSet();
        if (fresh.Listeners.Any(l => l.Port != active.Port && familyPids.Contains(l.Pid)))
            throw new PortsideException("This process also serves another port. Stop it in its original terminal.");

        // A shared parent (e.g. concurrently) can own another project's server.
        foreach (var p in active.Family)
        {
            if (active.Keys.Contains(new ProcessKey(p))) continue;
            var tree = fresh.Descendants(p.Pid).Select(d => d.Pid).ToHashSet();
            if (fresh.Listeners.Any(l => l.Port != active.Port && tree.Contains(l.Pid)))
                return active.Owners;
        }

        return active.Family;
    }

    public static void Perform(Binding previous, SystemSnapshot fresh)
    {
        var members = Validate(previous, fresh);
        var currentSid = WindowsTelemetry.CurrentUserSid;
        int currentPid = Environment.ProcessId;

        foreach (var p in members.OrderBy(m => m.Pid))
        {
            if (p.Pid <= 4 || p.Pid == currentPid || !string.Equals(p.OwnerSid, currentSid, StringComparison.OrdinalIgnoreCase) || p.StartedUtcTicks <= 0)
                continue;

            var now = WindowsTelemetry.Identity(p.Pid);
            if (now is null
                || !string.Equals(now.OwnerSid, p.OwnerSid, StringComparison.OrdinalIgnoreCase)
                || now.StartedUtcTicks != p.StartedUtcTicks
                || !Binding.PathsEqual(now.Cwd, p.Cwd)
                || !string.Equals(now.Name, p.Name, StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }

            IntPtr handle = Win32Native.OpenProcess(Win32Native.PROCESS_TERMINATE, false, (uint)p.Pid);
            if (handle == IntPtr.Zero)
                throw new PortsideException($"Couldn’t stop {p.Name} (PID {p.Pid}). Check its terminal.");

            try
            {
                if (!Win32Native.TerminateProcess(handle, 1))
                    throw new PortsideException($"Couldn’t stop {p.Name} (PID {p.Pid}). Check its terminal.");
            }
            finally
            {
                Win32Native.CloseHandle(handle);
            }
        }
    }

    public static bool TerminateUserProcess(int pid)
    {
        if (pid <= 4 || pid == Environment.ProcessId) return false;
        IntPtr handle = Win32Native.OpenProcess(Win32Native.PROCESS_TERMINATE, false, (uint)pid);
        if (handle == IntPtr.Zero) return false;
        try
        {
            return Win32Native.TerminateProcess(handle, 1);
        }
        finally
        {
            Win32Native.CloseHandle(handle);
        }
    }
}
