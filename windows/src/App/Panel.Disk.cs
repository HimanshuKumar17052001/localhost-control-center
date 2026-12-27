using System.Windows;
using System.Windows.Controls;

namespace Lcc.App;

/// The Disk section, only while the system drive is almost full: how much is free, and the
/// biggest developer folders, each with Show in Explorer. Nothing here deletes anything.
sealed partial class Panel
{
    readonly StackPanel disk = new();

    void DrawDisk()
    {
        bool shows = model.DiskShows;
        disk.Visibility = shows ? Visibility.Visible : Visibility.Collapsed;
        if (!shows || model.Disk is not { } space) return;
        var folders = model.BigFolders;
        Draw(disk, $"{Folds}|{space.PercentFree}|{DiskSpace.Bytes(space.Available)}|{model.SizesFolders}|{(folders is null ? "?" : string.Join(';', folders.Select(item => $"{item.Id},{item.SizeLabel}")))}", () =>
            Section(disk, "Disk", $"{space.PercentLabel} free", () =>
            {
                disk.Children.Add(Ui.Row(Ui.Icon("\uE7BA", Ui.Amber, 12), 26, Ui.Text("Disk is almost full"), $"{DiskSpace.Bytes(space.Available)} free of {DiskSpace.Bytes(space.Total)}", null,
                    Ui.Action("Hide for today", "Hide the disk warning until tomorrow", model.HideDiskForToday, "\uE7B3")));
                if (folders is null) { Plain(disk, "\uE721", model.SizesFolders ? "Looking for big folders…" : "Big folders are looked for while the panel is open"); return; }
                if (folders.Count == 0) Plain(disk, "\uE8B7", "No developer folder over 1 GB");
                foreach (var folder in folders)
                {
                    var row = Ui.Row(Ui.Icon("\uE8B7", Ui.Quiet, 12), 26, Ui.Text(folder.Title), Folders.Short(folder.Path), Ui.Text(folder.SizeLabel, 11, Ui.Quiet),
                        Ui.Action("Show", $"Show {folder.Title} in Explorer", () => DiskScan.Show(folder.Path), "\uEC50"));
                    row.ToolTip = $"{folder.Path}, {folder.SizeLabel}. The app never deletes it.";
                    disk.Children.Add(row);
                }
            }));
    }
}
