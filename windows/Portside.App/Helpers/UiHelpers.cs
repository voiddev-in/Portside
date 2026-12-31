using System.Diagnostics;
using System.IO;
using System.Windows;

namespace Portside.App.Helpers;

public static class UiHelpers
{
    public static string FormatBytes(ulong value)
    {
        double mib = value / 1048576.0;
        return mib >= 1024 ? $"{mib / 1024:0.00} GB" : $"{mib:0} MB";
    }

    public static void CopyText(string text)
    {
        if (string.IsNullOrEmpty(text)) return;
        try { System.Windows.Clipboard.SetText(text); }
        catch { }
    }

    public static void OpenUrl(Uri url)
    {
        try
        {
            Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true });
        }
        catch { }
    }

    public static void OpenInExplorer(string folderPath)
    {
        if (string.IsNullOrWhiteSpace(folderPath) || !Directory.Exists(folderPath)) return;
        try
        {
            Process.Start(new ProcessStartInfo("explorer.exe", $"\"{folderPath}\"") { UseShellExecute = true });
        }
        catch { }
    }
}
