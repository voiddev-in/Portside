using System.Windows;
using System.Windows.Controls;
using Portside.Core.Models;
using Forms = System.Windows.Forms;

namespace Portside.App.Views;

public partial class ServiceEditorDialog : Window
{
    private readonly Service _original;
    private readonly Action<Service> _onSave;
    private readonly Action _onOpenGuide;

    public ServiceEditorDialog(
        Service service,
        bool isNew,
        IReadOnlyList<string> projects,
        Action<Service> onSave,
        Action onOpenGuide)
    {
        _original = service;
        _onSave = onSave;
        _onOpenGuide = onOpenGuide;
        InitializeComponent();

        Title = isNew ? "Add service" : "Edit service";
        DialogTitle.Text = Title;
        SaveBtn.Content = isNew ? "Add service" : "Save changes";

        NameBox.Text = service.Name;
        foreach (var p in projects) ProjectCombo.Items.Add(p);
        ProjectCombo.Text = service.Project;
        FolderBox.Text = service.Folder;
        CommandBox.Text = service.Command;
        PortBox.Text = service.Port > 0 ? service.Port.ToString() : string.Empty;
    }

    private void OnInputChanged(object sender, TextChangedEventArgs e)
    {
        ErrorText.Visibility = Visibility.Collapsed;
        ErrorText.Text = string.Empty;
    }

    private void OnChooseFolderClick(object sender, RoutedEventArgs e)
    {
        using var dialog = new Forms.FolderBrowserDialog
        {
            Description = "Choose the working folder for this service",
            UseDescriptionForTitle = true
        };
        var expanded = Service.ExpandHome(FolderBox.Text);
        if (System.IO.Directory.Exists(expanded))
            dialog.SelectedPath = expanded;

        if (dialog.ShowDialog() == Forms.DialogResult.OK)
            FolderBox.Text = Service.AbbreviateHome(dialog.SelectedPath);
    }

    private void OnSaveClick(object sender, RoutedEventArgs e)
    {
        if (!int.TryParse(PortBox.Text.Trim(), out int port) || port is < 1 or > 65535)
        {
            ErrorText.Text = "Enter a TCP port between 1 and 65535.";
            ErrorText.Visibility = Visibility.Visible;
            PortBox.Focus();
            return;
        }

        var draft = _original with
        {
            Name = NameBox.Text,
            Project = ProjectCombo.Text,
            Folder = FolderBox.Text,
            Command = CommandBox.Text,
            Port = port
        };

        try
        {
            _onSave(draft);
            DialogResult = true;
            Close();
        }
        catch (Exception ex)
        {
            ErrorText.Text = ex.Message;
            ErrorText.Visibility = Visibility.Visible;
        }
    }

    private void OnOpenGuideClick(object sender, RoutedEventArgs e)
    {
        Close();
        _onOpenGuide();
    }
}
