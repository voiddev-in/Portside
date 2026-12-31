using System.Diagnostics;
using Portside.Core.Execution;
using Portside.Core.Models;
using Portside.Core.Startup;
using Portside.Core.Store;
using Portside.Core.Telemetry;
using Xunit;

namespace Portside.Tests;

public sealed class PortsideCoreTests : IDisposable
{
    private readonly string _workDir;

    public PortsideCoreTests()
    {
        // Include spaces and apostrophe to verify path handling
        _workDir = Path.Combine(Path.GetTempPath(), $"portside-checks-{Guid.NewGuid():N}", "a service's $folder");
        Directory.CreateDirectory(_workDir);
    }

    public void Dispose()
    {
        try { Directory.Delete(Path.GetDirectoryName(_workDir)!, recursive: true); }
        catch { }
    }

    private static string FindPython()
    {
        foreach (var candidate in new[] { "python", "python3" })
        {
            try
            {
                using var p = Process.Start(new ProcessStartInfo
                {
                    FileName = candidate,
                    Arguments = "--version",
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true
                });
                if (p is not null)
                {
                    p.WaitForExit(3000);
                    if (p.ExitCode == 0) return candidate;
                }
            }
            catch { }
        }
        throw new InvalidOperationException("Python 3 is required to run Portside integration tests.");
    }

    private static bool WaitUntil(Func<bool> condition, int timeoutMs = 8000)
    {
        var deadline = DateTimeOffset.UtcNow.AddMilliseconds(timeoutMs);
        while (DateTimeOffset.UtcNow < deadline)
        {
            if (condition()) return true;
            Thread.Sleep(40);
        }
        return condition();
    }

    [Fact]
    public void LaunchLoggingListenerAndExternalStopSafeguards()
    {
        var python = FindPython();
        var scriptPath = Path.Combine(_workDir, "fixture_server.py");
        File.WriteAllText(scriptPath, """
            import socket, sys, threading, time
            server = socket.socket()
            server.bind(("127.0.0.1", 0))
            server.listen()
            print(server.getsockname()[1], flush=True)
            print("listening", file=sys.stderr, flush=True)
            threading.Timer(30.0, lambda: sys.exit(0)).start()
            while True:
                time.sleep(1)
            """);

        string output = string.Empty;
        int? exitCode = null;
        var outputLock = new object();

        using var job = new ServiceJob(
            _workDir,
            $"{python} -I -u \"{scriptPath}\"",
            chunk => { lock (outputLock) output += chunk; },
            code => exitCode = code,
            new SynchronizationContext());

        try
        {
            Assert.True(WaitUntil(() =>
            {
                lock (outputLock) return output.Contains("listening", StringComparison.Ordinal) || exitCode is not null;
            }), $"Fixture did not start. Output: {output}");

            Assert.True(job.IsRunning);
            string digits;
            lock (outputLock)
            {
                digits = System.Text.RegularExpressions.Regex.Match(output, @"\d+").Value;
            }
            Assert.True(int.TryParse(digits, out int port), $"Could not parse port from: {output}");

            var service = new Service
            {
                Name = "Fixture",
                Project = "Tests",
                Folder = _workDir,
                Command = $"{python} -I -u \"{scriptPath}\"",
                Port = port
            }.Validated(Array.Empty<Service>());

            var snapshot = WindowsTelemetry.Sample();
            Assert.Null(snapshot.Error);

            var binding = snapshot.Bindings().FirstOrDefault(b => b.Port == port);
            Assert.NotNull(binding);

            var owner = binding.Owners.FirstOrDefault(o =>
                o.Pid == job.Pid || snapshot.Descendants(job.Pid).Any(d => d.Pid == o.Pid));
            Assert.NotNull(owner);
            Assert.Contains("127.0.0.1", binding.Addresses);
            Assert.True(binding.IsDevelopment, $"Unexpected development process: {owner.Name}");
            Assert.True(binding.Matches(service), "Service did not match its own working directory.");

            var unrelated = service with
            {
                Id = Guid.NewGuid(),
                Folder = Path.GetDirectoryName(_workDir)!
            };
            Assert.False(binding.Matches(unrelated), "A different folder was matched by port alone.");
            Assert.Throws<PortsideException>(() => unrelated.Validated(new[] { service }));

            Assert.Equal(owner.StartedUtcTicks, WindowsTelemetry.Identity(owner.Pid)?.StartedUtcTicks);

            // External stop validation
            var targets = ExternalStop.Validate(binding, WindowsTelemetry.Sample());
            Assert.Contains(targets, t => t.Pid == owner.Pid);

            var reused = owner with { StartedUtcTicks = owner.StartedUtcTicks + 1 };
            var socket = new LocalListener(owner.Pid, port, "127.0.0.1");
            var second = new LocalListener(owner.Pid, port == 65535 ? 65534 : port + 1, "127.0.0.1");

            var recycledSnapshot = new SystemSnapshot(
                new Dictionary<int, LocalProcess> { [owner.Pid] = reused },
                new[] { socket },
                "Normal",
                0,
                null);
            Assert.Throws<PortsideException>(() => ExternalStop.Validate(binding, recycledSnapshot));

            var multiPortSnapshot = new SystemSnapshot(
                new Dictionary<int, LocalProcess> { [owner.Pid] = owner },
                new[] { socket, second },
                "Normal",
                0,
                null);
            Assert.Throws<PortsideException>(() => ExternalStop.Validate(binding, multiPortSnapshot));

            job.Stop();
            Assert.True(WaitUntil(() => exitCode is not null));
            Assert.False(job.IsRunning);

            Assert.True(WaitUntil(() => !WindowsTelemetry.Sample().Listeners.Any(l => l.Pid == owner.Pid && l.Port == port)));
        }
        finally
        {
            job.Stop();
        }
    }

    [Fact]
    public void ProjectGroupingLogsIsolationAndExternalStop()
    {
        var python = FindPython();
        var file = Path.Combine(_workDir, "profiles.json");
        using var store = new ServiceStore(file, new SynchronizationContext());

        var freePorts = Enumerable.Range(42000, 1000)
            .Where(p => !WindowsTelemetry.PortUnavailable(p))
            .Take(3)
            .ToList();
        Assert.Equal(3, freePorts.Count);

        for (int i = 0; i < 3; i++)
        {
            int port = freePorts[i];
            var scriptPath = Path.Combine(_workDir, $"proj_{port}.py");
            File.WriteAllText(scriptPath, $$"""
                import socket, sys, threading, time
                server = socket.socket()
                server.bind(("127.0.0.1", {{port}}))
                server.listen()
                print("fixture-{{port}}", flush=True)
                threading.Timer(30.0, lambda: sys.exit(0)).start()
                while True:
                    time.sleep(1)
                """);

            store.Save(new Service
            {
                Name = $"Service {i}",
                Project = i < 2 ? "One" : "Two",
                Folder = _workDir,
                Command = $"{python} -I -u \"{scriptPath}\"",
                Port = port
            });
        }

        using var restored = new ServiceStore(file, new SynchronizationContext());
        Assert.Equal(store.Services, restored.Services);

        var a = store.Services[0];
        var b = store.Services[1];
        var c = store.Services[2];

        Assert.True(WaitUntil(() =>
        {
            store.Refresh();
            return store.Status(a).State == ServiceState.Stopped;
        }));

        store.Start(c);
        store.Page = AppSection.Project("One");
        store.StartProject();

        Assert.True(WaitUntil(() =>
        {
            store.Refresh();
            return store.Running.Count == 3 && store.Events.Count(e => e.Text.StartsWith("fixture-", StringComparison.Ordinal)) == 3;
        }, 12000), "Project did not launch all three services.");

        Assert.True(store.ShowProjectLogs);
        Assert.Equal(new[] { a, b }, store.InSection);
        Assert.Null(store.Status(a).External);
        Assert.Null(store.Status(b).External);

        store.StopProject();
        Assert.True(WaitUntil(() =>
        {
            store.Refresh();
            return store.Running.SequenceEqual(new[] { c })
                   && store.Status(a).State == ServiceState.Stopped
                   && store.Status(b).State == ServiceState.Stopped;
        }, 10000));

        store.ClearProject();
        Assert.All(store.Events, e => Assert.Equal(c.Id, e.ServiceId));
        Assert.Contains("fixture-", store.Logs[c.Id]);

        store.Stop(c);
        Assert.True(WaitUntil(() =>
        {
            store.Refresh();
            return store.ManagedCount == 0 && store.Running.Count == 0;
        }, 10000));

        // Cancelled start
        store.Start(a);
        store.Stop(a);
        Thread.Sleep(400);
        Assert.Equal(0, store.ManagedCount);

        // External stop
        using var external = new ServiceJob(_workDir, a.Command, _ => { }, _ => { }, new SynchronizationContext());
        try
        {
            Assert.True(WaitUntil(() =>
            {
                store.Refresh();
                return store.Status(a).External is not null;
            }, 10000), "External listener not discovered.");

            var owner = store.Status(a).External!;
            store.StopExternal(owner);
            Assert.True(WaitUntil(() =>
            {
                store.Refresh();
                return !external.IsRunning && store.Status(a).State == ServiceState.Stopped;
            }, 10000), "One-click external stop failed.");
        }
        finally
        {
            external.Stop();
        }
    }

    [Fact]
    public void StartupServiceNameValidation()
    {
        Assert.True(StartupTools.SupportsService("postgresql-x64-16"));
        Assert.True(StartupTools.SupportsService("redis"));
        Assert.False(StartupTools.SupportsService("../node"));
        Assert.False(StartupTools.SupportsService("--all"));
    }
}
