using System.ComponentModel;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Portside.App.Views;

public partial class GuideWindow : Window
{
    private string _topic = "folders";
    private int _step;

    private static readonly string[] FolderSteps =
    {
        "In Add service or Edit service, click Choose… and select your project folder.",
        "If Windows Defender Controlled Folder Access blocks a tool, review the folder and allow only trusted projects.",
        "If Windows Firewall prompts when a server binds to a port, allow Private networks only if you trust the server.",
        "Avoid storing project secrets in the Start command field; use .env files in your project folder.",
        "Return to Portside and start the service. Check Logs for any remaining errors."
    };

    private static readonly string[] LoginSteps =
    {
        "Open Apps → Startup in Windows Settings.",
        "Review entries that launch Node or background helpers at sign-in. Check their parent in Processes first.",
        "Toggle off any helper you do not need at sign-in. This leaves the app installed.",
        "For Windows Services (such as PostgreSQL or Redis), use Startup in Portside or services.msc to switch between Automatic and Manual.",
        "Return to Portside. Stop any server still running, then start it when you need it."
    };

    public GuideWindow()
    {
        InitializeComponent();
        Closing += OnGuideClosing;
    }

    private void OnGuideClosing(object? sender, CancelEventArgs e)
    {
        e.Cancel = true;
        Hide();
    }

    public void ShowTopic(string topic, bool openSettings = false)
    {
        _topic = topic == "login" ? "login" : "folders";
        _step = 0;
        TopicSelector.SelectedIndex = _topic == "login" ? 1 : 0;
        RenderSteps();
        Show();
        Activate();
        if (openSettings) OpenWindowsSettings();
    }

    private string[] CurrentSteps => _topic == "login" ? LoginSteps : FolderSteps;

    private void RenderSteps()
    {
        StepsPanel.Children.Clear();
        var steps = CurrentSteps;
        for (int i = 0; i < steps.Length; i++)
        {
            int index = i;
            bool isCurrent = i == _step;
            var btn = new System.Windows.Controls.Button
            {
                HorizontalContentAlignment = System.Windows.HorizontalAlignment.Stretch,
                Padding = new Thickness(10),
                Margin = new Thickness(0, 0, 0, 4),
                BorderThickness = new Thickness(0),
                Background = isCurrent
                    ? (System.Windows.Media.Brush)FindResource("PortsideChipBrush")
                    : System.Windows.Media.Brushes.Transparent
            };

            var row = new Grid();
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var badge = new Border
            {
                Width = 24,
                Height = 24,
                CornerRadius = new CornerRadius(12),
                Margin = new Thickness(0, 0, 10, 0),
                Background = isCurrent
                    ? (System.Windows.Media.Brush)FindResource("PortsidePrimaryButtonBrush")
                    : (System.Windows.Media.Brush)FindResource("PortsideSubtleBrush"),
                VerticalAlignment = VerticalAlignment.Top,
                Child = new TextBlock
                {
                    Text = i < _step ? "✓" : (i + 1).ToString(),
                    FontSize = 11,
                    FontWeight = FontWeights.Bold,
                    Foreground = isCurrent
                        ? System.Windows.Media.Brushes.White
                        : (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush"),
                    HorizontalAlignment = System.Windows.HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                }
            };

            var text = new TextBlock
            {
                Text = steps[i],
                FontSize = 12.5,
                TextWrapping = TextWrapping.Wrap,
                Foreground = isCurrent
                    ? (System.Windows.Media.Brush)FindResource("PortsideTextPrimaryBrush")
                    : (System.Windows.Media.Brush)FindResource("PortsideTextSecondaryBrush")
            };

            Grid.SetColumn(badge, 0);
            Grid.SetColumn(text, 1);
            row.Children.Add(badge);
            row.Children.Add(text);
            btn.Content = row;
            btn.Click += (_, _) => { _step = index; RenderSteps(); };
            StepsPanel.Children.Add(btn);
        }

        PrevBtn.IsEnabled = _step > 0;
        NextBtn.Content = _step == steps.Length - 1 ? "Done" : "Next";
    }

    private void OpenWindowsSettings()
    {
        var uri = _topic == "login" ? "ms-settings:startupapps" : "ms-settings:windowsdefender";
        try { Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true }); }
        catch { }
    }

    private void OnTopicChanged(object sender, SelectionChangedEventArgs e)
    {
        if (TopicSelector.SelectedItem is ComboBoxItem item && item.Tag is string tag)
        {
            _topic = tag;
            _step = 0;
            RenderSteps();
        }
    }

    private void OnOpenSettingsClick(object sender, RoutedEventArgs e) => OpenWindowsSettings();
    private void OnPrevClick(object sender, RoutedEventArgs e) { _step = Math.Max(0, _step - 1); RenderSteps(); }
    private void OnNextClick(object sender, RoutedEventArgs e)
    {
        if (_step >= CurrentSteps.Length - 1) Hide();
        else { _step++; RenderSteps(); }
    }
}
