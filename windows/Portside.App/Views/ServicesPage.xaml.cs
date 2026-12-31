using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using Portside.App.Helpers;
using Portside.Core.Models;
using Portside.Core.Store;

namespace Portside.App.Views;

public partial class ServicesPage : System.Windows.Controls.UserControl
{
    private const double DefaultServiceHeight = 215;
    private const double DefaultProjectHeight = 274;

    private readonly ServiceStore _store;
    private readonly MainWindow _window;
    private double _serviceHeight = DefaultServiceHeight;
    private double _projectHeight = DefaultProjectHeight;
    private bool _dragging;
    private bool _updatingFilterCombo;
    private double _dragStartY;
    private double _dragStartHeight;
    private Guid? _projectLogServiceFilter;

    public ServicesPage(ServiceStore store, MainWindow window)
    {
        _store = store;
        _window = window;
        InitializeComponent();
        _store.PropertyChanged += OnStorePropertyChanged;
        Render();
    }

    private void OnStorePropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        Dispatcher.InvokeAsync(Render);
    }

    private void Render()
    {
        var filtered = _store.Filtered;
        bool isEmpty = filtered.Count == 0;
        EmptyState.Visibility = isEmpty ? Visibility.Visible : Visibility.Collapsed;
        SplitRoot.Visibility = isEmpty ? Visibility.Collapsed : Visibility.Visible;

        if (isEmpty)
        {
            bool hasQuery = !string.IsNullOrEmpty(_store.Query);
            EmptyTitle.Text = hasQuery ? "No matching services" : "Add your first service";
            EmptySubtitle.Text = hasQuery
                ? "Try another service name, project or port."
                : "Save a folder, a start command and a port, or choose a running server.";
            EmptyActions.Visibility = hasQuery ? Visibility.Collapsed : Visibility.Visible;
            ClearSearchBtn.Visibility = hasQuery ? Visibility.Visible : Visibility.Collapsed;
            return;
        }

        bool isProject = _store.Page.Kind == AppSectionKind.Project;
        ProjectBar.Visibility = isProject ? Visibility.Visible : Visibility.Collapsed;
        if (isProject)
        {
            ToggleProjectLogsText.Text = _store.ShowProjectLogs ? "Service details" : "Project logs";
            StartProjectBtn.IsEnabled = _store.CanStartProject;
            StopProjectBtn.IsEnabled = _store.CanStopProject;
        }

        TopPane.Visibility = _store.ExpandLogs ? Visibility.Collapsed : Visibility.Visible;
        GripBar.Visibility = _store.ExpandLogs ? Visibility.Collapsed : Visibility.Visible;
        UpdateBottomHeight();

        RenderServiceRows(filtered);

        if (_store.ShowProjectLogs)
        {
            InspectorRoot.Visibility = Visibility.Collapsed;
            ProjectLogsRoot.Visibility = Visibility.Visible;
            RenderProjectLogs();
        }
        else if (_store.Active is { } active)
        {
            ProjectLogsRoot.Visibility = Visibility.Collapsed;
            InspectorRoot.Visibility = Visibility.Visible;
            RenderInspector(active);
        }
    }

    private void UpdateBottomHeight()
    {
        if (_store.ExpandLogs)
        {
            BottomRow.Height = new GridLength(1, GridUnitType.Star);
            return;
        }

        double available = SplitRoot.ActualHeight;
        double target = _store.ShowProjectLogs ? _projectHeight : _serviceHeight;
        if (available > 160)
        {
            double max = Math.Max(148, available - 144);
            double min = _store.ShowProjectLogs ? 172 : (_store.InspectorTab == 0 ? DefaultServiceHeight : 148);
            target = Math.Clamp(target, min, max);
        }
        BottomRow.Height = new GridLength(target, GridUnitType.Pixel);
    }

    private void RenderServiceRows(IReadOnlyList<Service> filtered)
    {
        ServicesListPanel.Children.Clear();
        var projects = filtered.Select(s => s.Project).Distinct(StringComparer.Ordinal).OrderBy(p => p, StringComparer.Ordinal);
        var activeId = _store.Active?.Id;

        foreach (var project in projects)
        {
            if (_store.Page.Kind == AppSectionKind.Services)
            {
                var header = new Grid { Margin = new Thickness(14, 6, 14, 4) };
                var projBtn = new System.Windows.Controls.Button
                {
                    Background = System.Windows.Media.Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    Padding = new Thickness(0),
                    Content = new TextBlock { Text = $"{project} ›", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush") },
                    HorizontalAlignment = System.Windows.HorizontalAlignment.Left
                };
                projBtn.Click += (_, _) => _store.Page = AppSection.Project(project);

                var logsBtn = new System.Windows.Controls.Button
                {
                    Background = System.Windows.Media.Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    Padding = new Thickness(0),
                    HorizontalAlignment = System.Windows.HorizontalAlignment.Right,
                    Foreground = (System.Windows.Media.Brush)FindResource("PortsideTealBrush"),
                    Content = new TextBlock { Text = "Project logs", FontSize = 12 }
                };
                logsBtn.Click += (_, _) =>
                {
                    _store.Page = AppSection.Project(project);
                    _store.ShowProjectLogs = true;
                };

                header.Children.Add(projBtn);
                header.Children.Add(logsBtn);
                ServicesListPanel.Children.Add(header);
            }

            foreach (var s in filtered.Where(svc => svc.Project == project))
            {
                var info = _store.Status(s);
                bool selected = !_store.ShowProjectLogs && activeId == s.Id;
                ServicesListPanel.Children.Add(BuildServiceRow(s, info, selected));
            }
        }
    }

    private UIElement BuildServiceRow(Service s, ServiceInfo info, bool selected)
    {
        var border = new Border
        {
            Height = 58,
            Padding = new Thickness(14, 0, 14, 0),
            CornerRadius = new CornerRadius(10),
            Margin = new Thickness(0, 1, 0, 1),
            Background = selected
                ? (System.Windows.Media.Brush)FindResource("PortsideChipBrush")
                : System.Windows.Media.Brushes.Transparent
        };

        var row = new Grid();
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(102) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(75) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(66) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(86) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(97) });

        var labels = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        labels.Children.Add(new TextBlock { Text = s.Name, FontSize = 14, FontWeight = FontWeights.SemiBold });
        labels.Children.Add(new TextBlock
        {
            Text = $"{s.Project} · {s.Runtime}",
            FontSize = 11.5,
            Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush")
        });
        Grid.SetColumn(labels, 0);
        row.Children.Add(labels);

        var statusColor = info.State switch
        {
            ServiceState.Running => System.Windows.Media.Color.FromRgb(26, 171, 110),
            ServiceState.Blocked or ServiceState.Failed => System.Windows.Media.Colors.Red,
            ServiceState.Starting or ServiceState.Stopping or ServiceState.Waiting => System.Windows.Media.Colors.Orange,
            _ => System.Windows.Media.Colors.Gray
        };
        var statusPanel = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        statusPanel.Children.Add(new System.Windows.Shapes.Ellipse { Width = 7, Height = 7, Fill = new SolidColorBrush(statusColor), Margin = new Thickness(0, 0, 6, 0) });
        statusPanel.Children.Add(new TextBlock { Text = info.State.DisplayName(), FontSize = 12, FontWeight = FontWeights.Medium });
        Grid.SetColumn(statusPanel, 1);
        row.Children.Add(statusPanel);

        if (info.State == ServiceState.Running)
        {
            var link = new Hyperlink(new Run($"{s.Port} ↗"));
            link.Click += (_, _) => UiHelpers.OpenUrl(s.Url);
            var tb = new TextBlock(link) { VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(tb, 2);
            row.Children.Add(tb);
        }
        else
        {
            var portTxt = new TextBlock
            {
                Text = s.Port.ToString(),
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush")
            };
            Grid.SetColumn(portTxt, 2);
            row.Children.Add(portTxt);
        }

        var cpuTxt = new TextBlock
        {
            Text = info.ProcessList.Count == 0 ? "—" : $"{info.Cpu:0.0}%",
            HorizontalAlignment = System.Windows.HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center
        };
        Grid.SetColumn(cpuTxt, 3);
        row.Children.Add(cpuTxt);

        var memTxt = new TextBlock
        {
            Text = info.ProcessList.Count == 0 ? "—" : UiHelpers.FormatBytes(info.Memory),
            HorizontalAlignment = System.Windows.HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center
        };
        Grid.SetColumn(memTxt, 4);
        row.Children.Add(memTxt);

        FrameworkElement actionEl;
        if (info.State is ServiceState.Stopped or ServiceState.Failed)
        {
            var startBtn = new System.Windows.Controls.Button { Content = "▶ Start", Padding = new Thickness(10, 4, 10, 4), HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
            startBtn.Click += (_, _) => { _store.Inspect(s, logs: true); _store.Start(s); };
            actionEl = startBtn;
        }
        else if (info.State == ServiceState.Blocked)
        {
            var inspectBtn = new System.Windows.Controls.Button { Content = "Inspect", Padding = new Thickness(10, 4, 10, 4), HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
            inspectBtn.Click += (_, _) => { _store.Page = AppSection.Ports; _store.Query = s.Port.ToString(); };
            actionEl = inspectBtn;
        }
        else if (info.State is ServiceState.Stopping or ServiceState.Checking)
        {
            actionEl = new TextBlock { Text = "…", HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
        }
        else
        {
            var stopBtn = new System.Windows.Controls.Button { Content = "■ Stop", Padding = new Thickness(10, 4, 10, 4), Foreground = System.Windows.Media.Brushes.Red, HorizontalAlignment = System.Windows.HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Center };
            stopBtn.Click += (_, _) => _store.Stop(s);
            actionEl = stopBtn;
        }
        Grid.SetColumn(actionEl, 5);
        row.Children.Add(actionEl);

        border.Child = row;
        border.MouseLeftButtonDown += (_, _) => _store.Inspect(s, logs: _store.InspectorTab == 1 && !_store.ShowProjectLogs);

        var menu = new ContextMenu();
        AddContextItem(menu, "Show logs", () => _store.Inspect(s, logs: true));
        AddContextItem(menu, "Copy URL", () => UiHelpers.CopyText(s.Url.AbsoluteUri));
        AddContextItem(menu, "Show in Explorer", () => UiHelpers.OpenInExplorer(s.Folder));
        menu.Items.Add(new Separator());
        var editItem = AddContextItem(menu, "Edit service…", () => _window.OpenServiceEditor(s, isNew: false));
        editItem.IsEnabled = !_store.Owns(s);
        var removeItem = AddContextItem(menu, "Remove service…", () => _store.Remove(s));
        removeItem.IsEnabled = !_store.Owns(s);
        border.ContextMenu = menu;

        return border;
    }

    private static MenuItem AddContextItem(ContextMenu menu, string label, Action action)
    {
        var item = new MenuItem { Header = label };
        item.Click += (_, _) => action();
        menu.Items.Add(item);
        return item;
    }

    private void RenderInspector(Service s)
    {
        var info = _store.Status(s);
        InspectorTitle.Text = s.Name;
        ExternalBadge.Visibility = info.External is not null ? Visibility.Visible : Visibility.Collapsed;
        EditServiceBtn.IsEnabled = !_store.Owns(s);
        RemoveServiceBtn.IsEnabled = !_store.Owns(s);

        DetailsTab.Visibility = _store.InspectorTab == 0 ? Visibility.Visible : Visibility.Collapsed;
        LogsTab.Visibility = _store.InspectorTab == 1 ? Visibility.Visible : Visibility.Collapsed;
        ProcessesTab.Visibility = _store.InspectorTab == 2 ? Visibility.Visible : Visibility.Collapsed;

        DetailAddressText.Text = s.Url.AbsoluteUri;
        DetailFolderText.Text = s.ShortFolder;
        DetailCommandText.Text = s.Command;
        DetailHintText.Text = info.External is not null
            ? "Started outside Portside. Choose Logs to restart here and capture new output."
            : info.State switch
            {
                ServiceState.Blocked => "Another process owns this port. Select Inspect to see it.",
                ServiceState.Failed => "The command failed. Check Logs for details.",
                ServiceState.Waiting => "The command is running but the configured port is not listening. Check Logs.",
                ServiceState.Running => "Managed by Portside. Close the window to keep the server running in the system tray.",
                ServiceState.Starting => "Waiting for the configured port to open.",
                _ => "Start runs this command in the working folder. The port must match the server’s configuration."
            };

        RestartHereBtn.Visibility = info.External is not null ? Visibility.Visible : Visibility.Collapsed;
        var logText = info.External is not null ? string.Empty : (_store.Logs.TryGetValue(s.Id, out var l) ? l : string.Empty);
        CopyLogsBtn.IsEnabled = !string.IsNullOrEmpty(logText);
        ClearLogsBtn.IsEnabled = !string.IsNullOrEmpty(logText);
        ServiceLogsText.Text = string.IsNullOrEmpty(logText)
            ? (info.External is null
                ? "Output will appear when the command prints to stdout or stderr."
                : "This server started in another terminal. Restart here to capture new logs. Earlier output stays in that terminal.")
            : logText;

        ServiceProcessesPanel.Children.Clear();
        if (info.ProcessList.Count == 0)
        {
            ServiceProcessesPanel.Children.Add(new TextBlock
            {
                Text = "No processes for this service.",
                Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush")
            });
        }
        else
        {
            foreach (var p in info.ProcessList.OrderByDescending(x => x.Memory))
            {
                var line = new Grid { Margin = new Thickness(0, 0, 0, 6) };
                line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
                line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(80) });
                line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });

                var n = new TextBlock { Text = p.Name, FontSize = 12 };
                var pid = new TextBlock { Text = $"PID {p.Pid}", FontSize = 12, Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush") };
                var cpu = new TextBlock { Text = $"{p.Cpu:0.0}%", FontSize = 12, HorizontalAlignment = System.Windows.HorizontalAlignment.Right };
                var mem = new TextBlock { Text = UiHelpers.FormatBytes(p.Memory), FontSize = 12, HorizontalAlignment = System.Windows.HorizontalAlignment.Right };

                Grid.SetColumn(n, 0);
                Grid.SetColumn(pid, 1);
                Grid.SetColumn(cpu, 2);
                Grid.SetColumn(mem, 3);
                line.Children.Add(n);
                line.Children.Add(pid);
                line.Children.Add(cpu);
                line.Children.Add(mem);
                ServiceProcessesPanel.Children.Add(line);
            }
        }
    }

    private void RenderProjectLogs()
    {
        var items = _store.InSection;
        var names = items.ToDictionary(s => s.Id, s => s.Name);

        _updatingFilterCombo = true;
        try
        {
            ProjectLogFilterCombo.Items.Clear();
            ProjectLogFilterCombo.Items.Add(new ComboBoxItem { Content = "All services", Tag = null });
            int selectedIdx = 0;
            for (int i = 0; i < items.Count; i++)
            {
                var s = items[i];
                ProjectLogFilterCombo.Items.Add(new ComboBoxItem { Content = s.Name, Tag = s.Id });
                if (_projectLogServiceFilter == s.Id) selectedIdx = i + 1;
            }
            ProjectLogFilterCombo.SelectedIndex = selectedIdx;
        }
        finally
        {
            _updatingFilterCombo = false;
        }

        var search = ProjectLogSearchBox.Text;
        var lines = _store.Events.Where(e =>
            names.ContainsKey(e.ServiceId)
            && (_projectLogServiceFilter is null || e.ServiceId == _projectLogServiceFilter)
            && (string.IsNullOrEmpty(search) || e.Text.Contains(search, StringComparison.OrdinalIgnoreCase))).ToList();

        ProjectLogsPanel.Children.Clear();
        if (lines.Count == 0)
        {
            ProjectLogsPanel.Children.Add(new TextBlock
            {
                Text = string.IsNullOrEmpty(search)
                    ? "New output from services started in Portside appears here."
                    : "No matching output.",
                Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush"),
                FontFamily = new System.Windows.Media.FontFamily("Consolas"),
                FontSize = 12
            });
            return;
        }

        foreach (var ev in lines)
        {
            var row = new Grid { Margin = new Thickness(0, 0, 0, 4) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var t = new TextBlock { Text = ev.Time.LocalDateTime.ToString("HH:mm:ss"), FontFamily = new System.Windows.Media.FontFamily("Consolas"), FontSize = 12, Margin = new Thickness(0, 0, 12, 0), Foreground = (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush") };
            var n = new TextBlock { Text = names.GetValueOrDefault(ev.ServiceId, ""), FontFamily = new System.Windows.Media.FontFamily("Consolas"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = (System.Windows.Media.Brush)FindResource("PortsideTealBrush") };
            var txt = new TextBlock { Text = ev.Text, FontFamily = new System.Windows.Media.FontFamily("Consolas"), FontSize = 12, TextWrapping = TextWrapping.Wrap };

            Grid.SetColumn(t, 0);
            Grid.SetColumn(n, 1);
            Grid.SetColumn(txt, 2);
            row.Children.Add(t);
            row.Children.Add(n);
            row.Children.Add(txt);
            ProjectLogsPanel.Children.Add(row);
        }

        if (FollowLogsCheck.IsChecked == true)
            ProjectLogsScroll.ScrollToEnd();
    }

    private void OnSplitRootSizeChanged(object sender, SizeChangedEventArgs e) => UpdateBottomHeight();

    private void OnGripMouseDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ClickCount == 2)
        {
            if (_store.ShowProjectLogs) _projectHeight = DefaultProjectHeight;
            else _serviceHeight = DefaultServiceHeight;
            UpdateBottomHeight();
            return;
        }
        _dragging = true;
        _dragStartY = e.GetPosition(SplitRoot).Y;
        _dragStartHeight = _store.ShowProjectLogs ? _projectHeight : _serviceHeight;
        GripBar.CaptureMouse();
    }

    private void OnGripMouseMove(object sender, System.Windows.Input.MouseEventArgs e)
    {
        if (!_dragging) return;
        double delta = _dragStartY - e.GetPosition(SplitRoot).Y;
        double next = _dragStartHeight + delta;
        if (_store.ShowProjectLogs) _projectHeight = next;
        else _serviceHeight = next;
        UpdateBottomHeight();
    }

    private void OnGripMouseUp(object sender, MouseButtonEventArgs e)
    {
        _dragging = false;
        GripBar.ReleaseMouseCapture();
    }

    private void OnViewPortsClick(object sender, RoutedEventArgs e) => _store.Page = AppSection.Ports;
    private void OnAddServiceClick(object sender, RoutedEventArgs e) => _window.OpenAddServiceDialog();
    private void OnClearSearchClick(object sender, RoutedEventArgs e) => _store.Query = string.Empty;
    private void OnToggleProjectLogsClick(object sender, RoutedEventArgs e) { _store.ShowProjectLogs = !_store.ShowProjectLogs; _store.InspectorTab = 0; _store.ExpandLogs = false; }
    private void OnStartProjectClick(object sender, RoutedEventArgs e) => _store.StartProject();
    private void OnStopProjectClick(object sender, RoutedEventArgs e) => _store.StopProject();
    private void OnTabDetails(object sender, RoutedEventArgs e) { _store.InspectorTab = 0; _store.ExpandLogs = false; }
    private void OnTabLogs(object sender, RoutedEventArgs e) => _store.InspectorTab = 1;
    private void OnTabProcesses(object sender, RoutedEventArgs e) { _store.InspectorTab = 2; _store.ExpandLogs = false; }
    private void OnOpenFolderClick(object sender, RoutedEventArgs e) { if (_store.Active is { } s) UiHelpers.OpenInExplorer(s.Folder); }
    private void OnEditServiceClick(object sender, RoutedEventArgs e) { if (_store.Active is { } s) _window.OpenServiceEditor(s, isNew: false); }
    private void OnRemoveServiceClick(object sender, RoutedEventArgs e) { if (_store.Active is { } s) _store.Remove(s); }
    private void OnCopyAddressClick(object sender, RoutedEventArgs e) { if (_store.Active is { } s) UiHelpers.CopyText(s.Url.AbsoluteUri); }
    private void OnCopyFolderClick(object sender, RoutedEventArgs e) { if (_store.Active is { } s) UiHelpers.CopyText(s.Folder); }
    private void OnCopyCommandClick(object sender, RoutedEventArgs e) { if (_store.Active is { } s) UiHelpers.CopyText(s.Command); }
    private void OnRestartHereClick(object sender, RoutedEventArgs e) { if (_store.Active is { } s) _store.RestartHere(s); }
    private void OnToggleExpandLogsClick(object sender, RoutedEventArgs e) => _store.ExpandLogs = !_store.ExpandLogs;
    private void OnCopyServiceLogsClick(object sender, RoutedEventArgs e) { if (_store.Active is { } s && _store.Logs.TryGetValue(s.Id, out var t)) UiHelpers.CopyText(t); }
    private void OnClearServiceLogsClick(object sender, RoutedEventArgs e) { if (_store.Active is { } s) _store.Clear(s); }

    private void OnProjectLogFilterChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_updatingFilterCombo) return;
        if (ProjectLogFilterCombo.SelectedItem is ComboBoxItem item)
            _projectLogServiceFilter = item.Tag as Guid?;
        RenderProjectLogs();
    }

    private void OnProjectLogSearchChanged(object sender, TextChangedEventArgs e) => RenderProjectLogs();

    private void OnCopyProjectLogsClick(object sender, RoutedEventArgs e)
    {
        var items = _store.InSection.ToDictionary(s => s.Id, s => s.Name);
        var text = string.Join("\n", _store.Events
            .Where(ev => items.ContainsKey(ev.ServiceId) && (_projectLogServiceFilter is null || ev.ServiceId == _projectLogServiceFilter))
            .Select(ev => $"{ev.Time.LocalDateTime:HH:mm:ss}  {items.GetValueOrDefault(ev.ServiceId, "")}  {ev.Text}"));
        UiHelpers.CopyText(text);
    }

    private void OnClearProjectLogsClick(object sender, RoutedEventArgs e)
    {
        if (_projectLogServiceFilter is { } id && _store.InSection.FirstOrDefault(s => s.Id == id) is { } svc)
            _store.Clear(svc);
        else
            _store.ClearProject();
    }
}
