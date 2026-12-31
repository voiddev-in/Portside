using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using Portside.Core.Interop;

namespace Portside.Core.Execution;

/// <summary>
/// Launches a foreground command inside a Windows Job Object so stopping the service
/// terminates the shell and all descendant workers (npm, vite, esbuild, python reloaders).
/// </summary>
public sealed class ServiceJob : IDisposable
{
    private const int BufferLimit = 64 * 1024;
    private readonly Process _process;
    private readonly IntPtr _jobHandle;
    private readonly Task _stdoutTask;
    private readonly Task _stderrTask;
    private readonly SynchronizationContext _sync;
    private readonly Action<string> _onOutput;
    private readonly Action<int> _onExit;
    private readonly object _bufferLock = new();
    private readonly List<byte> _pending = new();
    private bool _scheduled;
    private bool _truncated;
    private bool _exited;
    private bool _disposed;

    public int Pid { get; }
    public bool IsRunning => !_exited && !_disposed && !_process.HasExited;

    public ServiceJob(
        string directory,
        string command,
        Action<string> onOutput,
        Action<int> onExit,
        SynchronizationContext? syncContext = null)
    {
        _onOutput = onOutput;
        _onExit = onExit;
        _sync = syncContext ?? SynchronizationContext.Current ?? new SynchronizationContext();

        var path = Models.Service.ExpandHome(directory);
        if (string.IsNullOrWhiteSpace(path) || !Path.IsPathFullyQualified(path) || !Directory.Exists(path))
            throw new ArgumentException("Choose an existing project folder.", nameof(directory));
        if (string.IsNullOrWhiteSpace(command) || command.Contains('\0'))
            throw new ArgumentException("Enter a valid start command.", nameof(command));

        _jobHandle = CreateKillOnCloseJob();
        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = "cmd.exe",
                Arguments = $"/d /s /c \"{command}\"",
                WorkingDirectory = path,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8
            };

            ConfigureEnvironment(psi, path);

            _process = new Process { StartInfo = psi, EnableRaisingEvents = true };
            _process.Exited += (_, _) => HandleExit();

            if (!_process.Start())
                throw new InvalidOperationException("Failed to start process.");

            Pid = _process.Id;
            _process.StandardInput.Close();

            if (!Win32Native.AssignProcessToJobObject(_jobHandle, _process.Handle))
            {
                int err = Marshal.GetLastWin32Error();
                try { _process.Kill(entireProcessTree: true); } catch { }
                throw new InvalidOperationException($"Could not assign process to Job Object (Win32 error {err}).");
            }

            _stdoutTask = PumpStreamAsync(_process.StandardOutput.BaseStream);
            _stderrTask = PumpStreamAsync(_process.StandardError.BaseStream);
        }
        catch
        {
            if (_jobHandle != IntPtr.Zero) Win32Native.CloseHandle(_jobHandle);
            throw;
        }
    }

    public void Stop()
    {
        if (_disposed || _exited) return;
        try
        {
            if (_jobHandle != IntPtr.Zero)
                Win32Native.TerminateJobObject(_jobHandle, 1);
            else if (!_process.HasExited)
                _process.Kill(entireProcessTree: true);
        }
        catch (Exception ex)
        {
            PostOutput($"Stop failed: {ex.Message}\n");
        }
    }

    private async Task PumpStreamAsync(Stream stream)
    {
        byte[] buffer = new byte[BufferLimit];
        try
        {
            while (true)
            {
                int count = await stream.ReadAsync(buffer).ConfigureAwait(false);
                if (count <= 0) break;

                lock (_bufferLock)
                {
                    int excess = _pending.Count + count - BufferLimit;
                    if (excess > 0)
                    {
                        _pending.RemoveRange(0, excess);
                        _truncated = true;
                    }
                    for (int i = 0; i < count; i++)
                        _pending.Add(buffer[i]);

                    if (!_scheduled && !_exited)
                    {
                        _scheduled = true;
                        _ = Task.Delay(100).ContinueWith(_ => Deliver(final: false), TaskScheduler.Default);
                    }
                }
            }
        }
        catch
        {
            // Stream closed on exit
        }
    }

    private void HandleExit()
    {
        if (_exited) return;
        _exited = true;

        int code = -1;
        try
        {
            _process.WaitForExit(500);
            code = _process.ExitCode;
        }
        catch { }

        try
        {
            Task.WaitAll(new[] { _stdoutTask, _stderrTask }, 500);
        }
        catch { }

        Deliver(final: true);
        _sync.Post(_ => _onExit(code), null);
    }

    private void Deliver(bool final)
    {
        string chunk;
        lock (_bufferLock)
        {
            int end = _pending.Count;
            if (!final && end > 0)
            {
                for (int i = end - 1; i >= Math.Max(0, end - 4); i--)
                {
                    byte b = _pending[i];
                    if ((b & 0xC0) != 0x80)
                    {
                        int needed = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1;
                        if (end - i < needed) end = i;
                        break;
                    }
                }
            }

            if (end == 0)
            {
                _scheduled = false;
                return;
            }

            var span = CollectionsMarshal.AsSpan(_pending)[..end];
            var text = Encoding.UTF8.GetString(span);
            var prefix = _truncated ? "\n[… earlier output skipped …]\n" : string.Empty;
            chunk = prefix + text;
            _pending.RemoveRange(0, end);
            _truncated = false;
            _scheduled = !final && _pending.Count > 0;
        }

        PostOutput(chunk);
        if (_scheduled && !_exited)
            _ = Task.Delay(100).ContinueWith(_ => Deliver(final: false), TaskScheduler.Default);
    }

    private void PostOutput(string text) => _sync.Post(_ => _onOutput(text), null);

    private static unsafe IntPtr CreateKillOnCloseJob()
    {
        IntPtr job = Win32Native.CreateJobObjectW(IntPtr.Zero, null);
        if (job == IntPtr.Zero)
            throw new InvalidOperationException("Failed to create Windows Job Object.");

        var info = new Win32Native.JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
        info.BasicLimitInformation.LimitFlags = Win32Native.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;

        if (!Win32Native.SetInformationJobObject(job, Win32Native.JobObjectExtendedLimitInformation, &info, (uint)sizeof(Win32Native.JOBOBJECT_EXTENDED_LIMIT_INFORMATION)))
        {
            Win32Native.CloseHandle(job);
            throw new InvalidOperationException("Failed to configure Windows Job Object.");
        }
        return job;
    }

    private static void ConfigureEnvironment(ProcessStartInfo psi, string workingDirectory)
    {
        var userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);

        var extraPaths = new[]
        {
            Path.Combine(localAppData, "pnpm"),
            Path.Combine(appData, "npm"),
            Path.Combine(userProfile, ".bun", "bin"),
            Path.Combine(userProfile, ".cargo", "bin"),
            Path.Combine(userProfile, ".local", "bin"),
            Environment.GetEnvironmentVariable("PATH") ?? string.Empty
        };

        psi.Environment["PATH"] = string.Join(";", extraPaths.Where(p => !string.IsNullOrEmpty(p)));
        psi.Environment["NO_COLOR"] = "1";
        psi.Environment["TERM"] = "dumb";
        psi.Environment["PYTHONUNBUFFERED"] = "1";
        psi.Environment["PWD"] = workingDirectory;
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        if (_jobHandle != IntPtr.Zero)
            Win32Native.CloseHandle(_jobHandle);
        _process.Dispose();
    }
}
