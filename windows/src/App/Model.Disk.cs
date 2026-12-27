namespace Lcc.App;

/// The system drive's free space, once a minute, and while it is almost full the developer
/// folders that may fill it. Those are sized only while the panel is open, at most once an
/// hour. Nothing is ever deleted.
sealed partial class Model
{
    DiskWatch diskWatch = new();
    DateTime diskRead, foldersRead;
    bool readsDisk, sizesFolders;

    public DiskSpace? Disk { get; private set; }
    /// The largest folders over 1 GB; null until they were sized.
    public List<DiskFolder>? BigFolders { get; private set; }
    public bool SizesFolders => sizesFolders;
    /// The Disk section and the percent on the bar show.
    public bool DiskShows => Disk is not null && diskWatch.Shows(DateTime.Now);

    /// The menu's Warn When Disk Is Almost Full.
    public bool WarnsDisk
    {
        get => diskWatch.Value.Warns;
        set { diskWatch.SetWarns(value); Changed?.Invoke(); }
    }

    async Task ReadDisk()
    {
        SizeFolders();
        if (readsDisk || DateTime.UtcNow - diskRead < TimeSpan.FromMinutes(1)) return;
        (readsDisk, diskRead) = (true, DateTime.UtcNow);
        try
        {
            var space = await Task.Run(() => DiskSpace.Read());
            bool shown = DiskShows;
            bool changed = space?.PercentFree != Disk?.PercentFree || (space is null) != (Disk is null) || DiskSpace.Bytes(space?.Available ?? 0) != DiskSpace.Bytes(Disk?.Available ?? 0);
            Disk = space;
            if (diskWatch.Ingest(space) && diskWatch.Value.Warns && space is not null)
                Say(new Toast("Disk is almost full", $"{space.PercentLabel} free", $"{DiskSpace.Bytes(space.Available)} left. Click to see what is big.", ToastKind.Warning, Section: "Disk"));
            if (changed || shown != DiskShows) Changed?.Invoke();
            SizeFolders();
        }
        catch (Exception) { }
        finally { readsDisk = false; }
    }

    /// While the panel is open and the disk is low; it stops when the panel closes.
    async void SizeFolders()
    {
        if (!DiskShows || !isOpen || sizesFolders || (BigFolders is not null && DateTime.UtcNow - foldersRead < TimeSpan.FromHours(1))) return;
        sizesFolders = true;
        Changed?.Invoke();
        try
        {
            var candidates = DiskScan.Candidates(Folders.Home, Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), Settings.Value.Repos.ToList());
            if (await Task.Run(() => DiskScan.Sizes(candidates, () => !isOpen, TimeSpan.FromSeconds(20))) is { } found) (BigFolders, foldersRead) = (found, DateTime.UtcNow);
        }
        catch (Exception) { }
        finally { sizesFolders = false; }
        Changed?.Invoke();
    }

    public void HideDiskForToday()
    {
        diskWatch.HideForToday(DateTime.Now);
        Changed?.Invoke();
    }
}
