using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Principal;
using Portside.Core.Interop;
using Portside.Core.Models;

namespace Portside.Core.Telemetry;

public static class WindowsTelemetry
{
    private readonly record struct Counter(long StartedUtcTicks, long CpuTicks, long TimestampTicks);

    private static readonly object LockObj = new();
    private static Dictionary<int, Counter> _previous = new();

    public static string CurrentUserSid { get; } =
        WindowsIdentity.GetCurrent().User?.Value ?? string.Empty;

    public static SystemSnapshot Sample()
    {
        lock (LockObj)
        {
            var processes = new Dictionary<int, LocalProcess>();
            var counters = new Dictionary<int, Counter>();
            var nowTimestamp = Stopwatch.GetTimestamp();
            bool snapshotFailed = false;

            IntPtr snap = Win32Native.CreateToolhelp32Snapshot(Win32Native.TH32CS_SNAPPROCESS, 0);
            if (snap == new IntPtr(-1))
            {
                snapshotFailed = true;
            }
            else
            {
                try
                {
                    unsafe
                    {
                        var entry = new Win32Native.PROCESSENTRY32W
                        {
                            dwSize = (uint)sizeof(Win32Native.PROCESSENTRY32W)
                        };

                        if (Win32Native.Process32FirstW(snap, ref entry))
                        {
                            do
                            {
                                int pid = (int)entry.th32ProcessID;
                                if (pid <= 0) continue;

                                string exeName = new string(entry.szExeFile);
                                _previous.TryGetValue(pid, out var lastCounter);
                                if (ReadProcess(pid, (int)entry.th32ParentProcessID, exeName, lastCounter, nowTimestamp, out var proc, out var counter))
                                {
                                    processes[pid] = proc;
                                    counters[pid] = counter;
                                }
                            } while (Win32Native.Process32NextW(snap, ref entry));
                        }
                        else
                        {
                            snapshotFailed = true;
                        }
                    }
                }
                finally
                {
                    Win32Native.CloseHandle(snap);
                }
            }

            _previous = counters;

            var listeners = ReadAllListeners();
            var (pressure, swapBytes) = ReadMemoryStatus();

            bool failed = snapshotFailed || processes.Count == 0 || !processes.ContainsKey(Environment.ProcessId);
            return new SystemSnapshot(
                processes,
                listeners,
                pressure,
                swapBytes,
                failed ? "Could not read the complete process list. Refresh and try again." : null);
        }
    }

    public static LocalProcess? Identity(int pid)
    {
        if (pid <= 0) return null;
        int parentPid = 0;
        string exeName = string.Empty;

        IntPtr snap = Win32Native.CreateToolhelp32Snapshot(Win32Native.TH32CS_SNAPPROCESS, 0);
        if (snap != new IntPtr(-1))
        {
            try
            {
                unsafe
                {
                    var entry = new Win32Native.PROCESSENTRY32W { dwSize = (uint)sizeof(Win32Native.PROCESSENTRY32W) };
                    if (Win32Native.Process32FirstW(snap, ref entry))
                    {
                        do
                        {
                            if ((int)entry.th32ProcessID == pid)
                            {
                                parentPid = (int)entry.th32ParentProcessID;
                                exeName = new string(entry.szExeFile);
                                break;
                            }
                        } while (Win32Native.Process32NextW(snap, ref entry));
                    }
                }
            }
            finally
            {
                Win32Native.CloseHandle(snap);
            }
        }

        return ReadProcess(pid, parentPid, exeName, default, Stopwatch.GetTimestamp(), out var proc, out _)
            ? proc
            : null;
    }

    private static bool ReadProcess(
        int pid,
        int parentPid,
        string fallbackName,
        Counter last,
        long nowTimestamp,
        out LocalProcess process,
        out Counter counter)
    {
        process = default!;
        counter = default;

        IntPtr handle = Win32Native.OpenProcess(
            Win32Native.PROCESS_QUERY_INFORMATION | Win32Native.PROCESS_VM_READ,
            false,
            (uint)pid);
        bool canReadVm = handle != IntPtr.Zero;

        if (!canReadVm)
        {
            handle = Win32Native.OpenProcess(Win32Native.PROCESS_QUERY_LIMITED_INFORMATION, false, (uint)pid);
            if (handle == IntPtr.Zero) return false;
        }

        try
        {
            if (!Win32Native.GetProcessTimes(handle, out long creation, out _, out long kernel, out long user))
                return false;

            if (creation <= 0) return false;

            string exePath = QueryImagePath(handle);
            string name = !string.IsNullOrEmpty(exePath) ? Path.GetFileName(exePath) : fallbackName;
            string ownerSid = ReadOwnerSid(handle);
            ulong memory = ReadMemoryBytes(handle);
            string cwd = canReadVm ? ReadCurrentDirectory(handle) : string.Empty;

            long cpuTicks = kernel + user;
            double cpu = 0.0;
            if (last.StartedUtcTicks == creation && nowTimestamp > last.TimestampTicks && cpuTicks >= last.CpuTicks)
            {
                double elapsedSeconds = (double)(nowTimestamp - last.TimestampTicks) / Stopwatch.Frequency;
                double cpuSeconds = (cpuTicks - last.CpuTicks) / 10_000_000.0;
                if (elapsedSeconds > 0)
                    cpu = 100.0 * cpuSeconds / elapsedSeconds;
            }

            process = new LocalProcess(pid, parentPid, ownerSid, name, exePath, cwd, creation, memory, cpu);
            counter = new Counter(creation, cpuTicks, nowTimestamp);
            return true;
        }
        finally
        {
            Win32Native.CloseHandle(handle);
        }
    }

    private static unsafe string QueryImagePath(IntPtr handle)
    {
        Span<char> buffer = stackalloc char[1024];
        uint size = (uint)buffer.Length;
        fixed (char* ptr = buffer)
        {
            if (Win32Native.QueryFullProcessImageNameW(handle, 0, ptr, ref size) && size > 0)
                return new string(ptr, 0, (int)size);
        }
        return string.Empty;
    }

    private static string ReadOwnerSid(IntPtr processHandle)
    {
        if (!Win32Native.OpenProcessToken(processHandle, Win32Native.TOKEN_QUERY, out IntPtr token))
            return string.Empty;

        try
        {
            Win32Native.GetTokenInformation(token, Win32Native.TokenUser, IntPtr.Zero, 0, out uint needed);
            if (needed == 0) return string.Empty;

            IntPtr buffer = Marshal.AllocHGlobal((int)needed);
            try
            {
                if (!Win32Native.GetTokenInformation(token, Win32Native.TokenUser, buffer, needed, out _))
                    return string.Empty;

                IntPtr sidPtr = Marshal.ReadIntPtr(buffer);
                if (Win32Native.ConvertSidToStringSidW(sidPtr, out IntPtr strPtr))
                {
                    try
                    {
                        return Marshal.PtrToStringUni(strPtr) ?? string.Empty;
                    }
                    finally
                    {
                        Win32Native.LocalFree(strPtr);
                    }
                }
                return string.Empty;
            }
            finally
            {
                Marshal.FreeHGlobal(buffer);
            }
        }
        finally
        {
            Win32Native.CloseHandle(token);
        }
    }

    private static unsafe ulong ReadMemoryBytes(IntPtr handle)
    {
        Win32Native.PROCESS_MEMORY_COUNTERS_EX counters = default;
        counters.cb = (uint)sizeof(Win32Native.PROCESS_MEMORY_COUNTERS_EX);
        if (Win32Native.GetProcessMemoryInfo(handle, out counters, counters.cb))
        {
            ulong priv = counters.PrivateUsage.ToUInt64();
            return priv > 0 ? priv : counters.WorkingSetSize.ToUInt64();
        }
        return 0;
    }

    private static unsafe string ReadCurrentDirectory(IntPtr handle)
    {
        if (!Environment.Is64BitProcess) return string.Empty;
        if (Win32Native.IsWow64Process(handle, out bool isWow64) && isWow64)
            return string.Empty;

        var pbi = new Win32Native.PROCESS_BASIC_INFORMATION();
        int status = Win32Native.NtQueryInformationProcess(handle, 0, ref pbi, (uint)sizeof(Win32Native.PROCESS_BASIC_INFORMATION), out _);
        if (status != 0 || pbi.PebBaseAddress == IntPtr.Zero)
            return string.Empty;

        // 64-bit PEB -> ProcessParameters at offset 0x20
        IntPtr processParams = IntPtr.Zero;
        if (!Win32Native.ReadProcessMemory(handle, IntPtr.Add(pbi.PebBaseAddress, 0x20), &processParams, (UIntPtr)IntPtr.Size, out _) || processParams == IntPtr.Zero)
            return string.Empty;

        // 64-bit RTL_USER_PROCESS_PARAMETERS -> CurrentDirectory.DosPath (UNICODE_STRING) at offset 0x38
        Win32Native.UNICODE_STRING dosPath = default;
        if (!Win32Native.ReadProcessMemory(handle, IntPtr.Add(processParams, 0x38), &dosPath, (UIntPtr)sizeof(Win32Native.UNICODE_STRING), out _)
            || dosPath.Length == 0 || dosPath.Length > 4096 || dosPath.Buffer == IntPtr.Zero)
            return string.Empty;

        int charCount = dosPath.Length / 2;
        char[] chars = new char[charCount];
        fixed (char* ptr = chars)
        {
            if (!Win32Native.ReadProcessMemory(handle, dosPath.Buffer, ptr, dosPath.Length, out _))
                return string.Empty;
        }

        var path = new string(chars);
        if (path.Length > 3)
            path = path.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        return path;
    }

    private static List<LocalListener> ReadAllListeners()
    {
        var set = new HashSet<LocalListener>();
        ReadTcpTable(Win32Native.AF_INET, set);
        ReadTcpTable(Win32Native.AF_INET6, set);
        return set.OrderBy(l => l.Port).ThenBy(l => l.Pid).ThenBy(l => l.Address, StringComparer.Ordinal).ToList();
    }

    private static unsafe void ReadTcpTable(int addressFamily, HashSet<LocalListener> listeners)
    {
        int size = 0;
        uint result = Win32Native.GetExtendedTcpTable(IntPtr.Zero, ref size, true, addressFamily, Win32Native.TCP_TABLE_OWNER_PID_LISTENER, 0);
        if (result != Win32Native.ERROR_INSUFFICIENT_BUFFER || size <= 0)
            return;

        IntPtr buffer = Marshal.AllocHGlobal(size);
        try
        {
            if (Win32Native.GetExtendedTcpTable(buffer, ref size, true, addressFamily, Win32Native.TCP_TABLE_OWNER_PID_LISTENER, 0) != 0)
                return;

            int count = Marshal.ReadInt32(buffer);
            IntPtr rowPtr = IntPtr.Add(buffer, 4);

            if (addressFamily == Win32Native.AF_INET)
            {
                int rowSize = sizeof(Win32Native.MIB_TCPROW_OWNER_PID);
                for (int i = 0; i < count; i++)
                {
                    var row = *(Win32Native.MIB_TCPROW_OWNER_PID*)IntPtr.Add(rowPtr, i * rowSize);
                    int port = IPAddress.NetworkToHostOrder((short)(row.dwLocalPort & 0xFFFF)) & 0xFFFF;
                    var addr = new IPAddress(row.dwLocalAddr).ToString();
                    listeners.Add(new LocalListener((int)row.dwOwningPid, port, addr));
                }
            }
            else
            {
                int rowSize = sizeof(Win32Native.MIB_TCP6ROW_OWNER_PID);
                for (int i = 0; i < count; i++)
                {
                    var row = *(Win32Native.MIB_TCP6ROW_OWNER_PID*)IntPtr.Add(rowPtr, i * rowSize);
                    int port = IPAddress.NetworkToHostOrder((short)(row.dwLocalPort & 0xFFFF)) & 0xFFFF;
                    var bytes = new ReadOnlySpan<byte>(row.ucLocalAddr, 16);
                    var addr = new IPAddress(bytes).ToString();
                    listeners.Add(new LocalListener((int)row.dwOwningPid, port, addr));
                }
            }
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    public static bool PortUnavailable(int port)
    {
        if (port is < 1 or > 65535) return true;

        static bool Busy(IPAddress ip, int port)
        {
            try
            {
                using var socket = new Socket(ip.AddressFamily, SocketType.Stream, ProtocolType.Tcp);
                socket.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                socket.Bind(new IPEndPoint(ip, port));
                return false;
            }
            catch (SocketException ex)
            {
                return ex.SocketErrorCode != SocketError.AddressFamilyNotSupported;
            }
        }

        return Busy(IPAddress.Any, port)
               || Busy(IPAddress.IPv6Any, port)
               || Busy(IPAddress.Loopback, port)
               || Busy(IPAddress.IPv6Loopback, port);
    }

    private static (string Pressure, ulong SwapBytes) ReadMemoryStatus()
    {
        var status = new Win32Native.MEMORYSTATUSEX { dwLength = (uint)Marshal.SizeOf<Win32Native.MEMORYSTATUSEX>() };
        if (!Win32Native.GlobalMemoryStatusEx(ref status))
            return ("Unknown", 0);

        string pressure = status.dwMemoryLoad switch
        {
            >= 90 => "Critical",
            >= 75 => "Elevated",
            _ => "Normal"
        };

        ulong committed = status.ullTotalPageFile >= status.ullAvailPageFile
            ? status.ullTotalPageFile - status.ullAvailPageFile
            : 0;
        return (pressure, committed);
    }
}
