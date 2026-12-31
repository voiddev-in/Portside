using System.ComponentModel;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using Portside.App.Helpers;
using Portside.Core.Execution;
using Portside.Core.Models;
using Portside.Core.Store;
using Portside.Core.Telemetry;

namespace Portside.App.Views;

public partial class ActivityPage : System.Windows.Controls.UserControl
{
    private enum ScopeKind { All, Development, Apps }
    private enum SortField { Name, Pid, Cpu, Memory }

    private readonly ServiceStore _store;
    private readonly MainWindow _window;
    private ScopeKind _scope = ScopeKind.All;
    private SortField _sort = SortField.Memory;
    private bool _descending = true;
    private readonly HashSet<ProcessKey> _pending = new();

    public ActivityPage(ServiceStore store, MainWindow window)
    {
        _store = store;
        _window = window;
        InitializeComponent();
        _store.PropertyChanged += OnStorePropertyChanged;
        Render();
    }

    private void OnStorePropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(ServiceStore.VisibleProcesses) or nameof(ServiceStore.Query))
            Dispatcher.InvokeAsync(Render);
    }

    private void Render()
    {
        var query = _store.Query.Trim();
        var entries = ProcessProtection.BuildEntries(_store).Where(entry =>
        {
            if (_scope == ScopeKind.Development && !entry.Development) return false;
            if (_scope == ScopeKind.Apps && !entry.HasMainWindow) return false;
            if (string.IsNullOrEmpty(query)) return true;
            var p = entry.Process;
            return $"{entry.Name} {p.Name} {p.Pid} {entry.Origin} {p.Cwd} {entry.PortList}"
                .Contains(query, StringComparison.OrdinalIgnoreCase);
        });

        IEnumerable<ActivityEntry> sorted = _sort switch
        {
            SortField.Name => _descending
                ? entries.OrderByDescending(e => e.Name, StringComparer.CurrentCultureIgnoreCase).ThenBy(e => e.Process.Pid)
                : entries.OrderBy(e => e.Name, StringComparer.CurrentCultureIgnoreCase).ThenBy(e => e.Process.Pid),
            SortField.Cpu => _descending
                ? entries.OrderByDescending(e => e.Process.Cpu).ThenBy(e => e.Process.Pid)
                : entries.OrderBy(e => e.Process.Cpu).ThenBy(e => e.Process.Pid),
            SortField.Memory => _descending
                ? entries.OrderByDescending(e => e.Process.Memory).ThenBy(e => e.Process.Pid)
                : entries.OrderBy(e => e.Process.Memory).ThenBy(e => e.Process.Pid),
            _ => _descending
                ? entries.OrderByDescending(e => e.Process.Pid)
                : entries.OrderBy(e => e.Process.Pid)
        };

        var list = sorted.ToList();
        ulong totalMem = list.Aggregate(0UL, (acc, e) => acc + e.Process.Memory);
        SummaryText.Text = $"{list.Count} shown  ·  {UiHelpers.FormatBytes(totalMem)}";

        ActivityPanel.Children.Clear();
        if (list.Count == 0)
        {
            ActivityPanel.Children.Add(new TextBlock
            {
                Text = "No matching processes",
                Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush"),
                Margin = new Thickness(0, 32, 0, 0),
                HorizontalAlignment = System.Windows.HorizontalAlignment.Center
            });
            return;
        }

        foreach (var item in list)
            ActivityPanel.Children.Add(BuildRow(item));
    }

    private UIElement BuildRow(ActivityEntry item)
    {
        var p = item.Process;
        var subtitle = string.IsNullOrEmpty(p.Cwd) ? item.Origin : $"{item.Origin}  ·  {item.Folder}";

        var row = new Grid
        {
            Height = 52,
            Margin = new Thickness(14, 1, 14, 1)
        };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(58) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(75) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(68) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(86) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(112) });

        var labels = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        labels.Children.Add(new TextBlock { Text = item.Name, FontSize = 13, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis });
        labels.Children.Add(new TextBlock { Text = subtitle, FontSize = 11.5, Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush"), TextTrimming = TextTrimming.CharacterEllipsis });
        Grid.SetColumn(labels, 0);
        row.Children.Add(labels);

        var pidText = new TextBlock { Text = p.Pid.ToString(), HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center, Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush") };
        Grid.SetColumn(pidText, 1);
        row.Children.Add(pidText);

        var portsText = new TextBlock
        {
            Text = item.Ports.Count == 0 ? "—" : item.PortList,
            HorizontalAlignment = System.Windows.HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
            Foreground = item.Ports.Count == 0
                ? (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush")
                : (System.Windows.Media.Brush)FindResource("PortsideTealBrush")
        };
        Grid.SetColumn(portsText, 2);
        row.Children.Add(portsText);

        var cpuText = new TextBlock { Text = $"{p.Cpu:0.0}%", HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(cpuText, 3);
        row.Children.Add(cpuText);

        var memText = new TextBlock { Text = UiHelpers.FormatBytes(p.Memory), FontWeight = FontWeights.Medium, HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(memText, 4);
        row.Children.Add(memText);

        FrameworkElement actionEl;
        if (item.Protection is { } reason)
        {
            actionEl = new TextBlock
            {
                Text = "🔒 Read-only",
                FontSize = 11.5,
                Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush"),
                HorizontalAlignment = System.Windows.HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center,
                ToolTip = reason
            };
        }
        else if (_pending.Contains(item.Id))
        {
            actionEl = new TextBlock { Text = "Stopping…", FontSize = 11.5, HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center, Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush") };
        }
        else
        {
            var btn = new System.Windows.Controls.Button { Content = item.ActionLabel, Padding = new Thickness(10, 3, 10, 3), Foreground = System.Windows.Media.Brushes.Red, HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
            btn.Click += (_, _) => RequestStop(item);
            actionEl = btn;
        }
        Grid.SetColumn(actionEl, 5);
        row.Children.Add(actionEl);

        var menu = new ContextMenu();
        var copyPid = new MenuItem { Header = "Copy PID" };
        copyPid.Click += (_, _) => UiHelpers.CopyText(p.Pid.ToString());
        menu.Items.Add(copyPid);
        if (!string.IsNullOrEmpty(p.Cwd))
        {
            var copyFolder = new MenuItem { Header = "Copy folder path" };
            copyFolder.Click += (_, _) => UiHelpers.CopyText(p.Cwd);
            var openFolder = new MenuItem { Header = "Show in Explorer" };
            openFolder.Click += (_, _) => UiHelpers.OpenInExplorer(p.Cwd);
            menu.Items.Add(copyFolder);
            menu.Items.Add(openFolder);
        }
        row.ContextMenu = menu;

        return row;
    }

    private void RequestStop(ActivityEntry item)
    {
        var p = item.Process;
        if (item.Protection is not null || _pending.Contains(item.Id)) return;

        if (item.Service is { } svc && _store.Status(svc).External is { } ext && ext.Family.Any(m => new ProcessKey(m) == item.Id))
        {
            _store.Stop(svc);
            return;
        }

        var now = WindowsTelemetry.Identity(p.Pid);
        if (now is null
            || new ProcessKey(now) != item.Id
            || !string.Equals(now.OwnerSid, WindowsTelemetry.CurrentUserSid, StringComparison.OrdinalIgnoreCase)
            || !string.Equals(now.Name, p.Name, StringComparison.OrdinalIgnoreCase)
            || !Portside.Core.Models.Binding.PathsEqual(now.Cwd, p.Cwd)
            || now.ParentPid != p.ParentPid
            || now.Pid <= 4
            || now.Pid == Environment.ProcessId)
        {
            _store.Issue = "The process changed or exited. Refresh and review the current process.";
            _store.Refresh();
            return;
        }

        if (item.Service is { } ownedSvc)
        {
            if (!_store.Owns(ownedSvc) || !_store.Status(ownedSvc).ProcessList.Any(m => new ProcessKey(m) == item.Id))
            {
                _store.Issue = "The service changed. Refresh and try again.";
                return;
            }
            _store.Stop(ownedSvc);
        }
        else if (item.HasMainWindow)
        {
            try
            {
                using var proc = Process.GetProcessById(p.Pid);
                if (proc.HasExited || !proc.CloseMainWindow())
                {
                    _store.Issue = $"Couldn’t request a normal close. Check {item.Name} directly.";
                    return;
                }
            }
            catch
            {
                _store.Issue = $"Couldn’t request a normal close. Check {item.Name} directly.";
                return;
            }
        }
        else
        {
            if (!ExternalStop.TerminateUserProcess(p.Pid))
            {
                _store.Issue = $"Couldn’t stop {item.Name}. Check its terminal.";
                return;
            }
        }

        _pending.Add(item.Id);
        Render();

        _ = Task.Delay(600).ContinueWith(_ => Dispatcher.InvokeAsync(() => _store.Refresh()), TaskScheduler.Default);
        _ = Task.Delay(8000).ContinueWith(_ => Dispatcher.InvokeAsync(() =>
        {
            _pending.Remove(item.Id);
            var active = WindowsTelemetry.Identity(p.Pid);
            if (active is not null && new ProcessKey(active) == item.Id)
                _store.Issue = $"{item.Name} (PID {p.Pid}) is still running. Check for open dialogs or terminal output.";
            _store.Refresh();
        }), TaskScheduler.Default);
    }

    private void OnScopeChanged(object sender, RoutedEventArgs e)
    {
        if (!IsLoaded || _store is null || ScopeAllBtn is null || ScopeDevBtn is null || ScopeAppsBtn is null) return;
        _scope = ScopeDevBtn.IsChecked == true ? ScopeKind.Development
            : (ScopeAppsBtn.IsChecked == true ? ScopeKind.Apps : ScopeKind.All);
        Render();
    }

    private void ToggleSort(SortField field)
    {
        if (_sort == field) _descending = !_descending;
        else { _sort = field; _descending = field is SortField.Memory or SortField.Cpu; }
        Render();
    }

    private void OnSortName(object sender, RoutedEventArgs e) => ToggleSort(SortField.Name);
    private void OnSortPid(object sender, RoutedEventArgs e) => ToggleSort(SortField.Pid);
    private void OnSortCpu(object sender, RoutedEventArgs e) => ToggleSort(SortField.Cpu);
    private void OnSortMemory(object sender, RoutedEventArgs e) => ToggleSort(SortField.Memory);
}
