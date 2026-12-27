namespace Lcc.App;

/// The welcome a new install opens with: the setup steps, each done with its own button.
/// It goes away for good with Done or Skip. Someone who used the app before never sees it.
sealed partial class Model
{
    public sealed record Step(string Title, string Detail, string Button, bool IsDone, Action Do);

    /// Set by Program: the menu's Start with Windows.
    public Func<bool> StartsWithWindows { get; set; } = () => false;
    public Action ToggleStartWithWindows { get; set; } = () => { };
    /// The run box's shell hook, when there is one to set up: whether it is in the profile,
    /// and what shows its setup.
    public Func<bool>? HasShellHook { get; set; }
    public Action? SetUpShellHook { get; set; }

    public bool ShowsWelcome => Settings.Value.Welcomed == false;

    /// At the first start only: written at once, so a new install quit before Done still has
    /// it the next time.
    void DecideWelcome()
    {
        if (Settings.Value.Welcomed is not null) return;
        Settings.Value.Welcomed = !Settings.IsNew;
        Settings.Save();
    }

    public List<Step> WelcomeSteps()
    {
        var steps = new List<Step>();
        if (HasShellHook is { } has && SetUpShellHook is { } setUp) steps.Add(new("Terminal commands", "One line in your PowerShell profile", "Set Up…", has(), setUp));
        steps.Add(new("Start with Windows", "Back after a restart", "Turn On", StartsWithWindows(), () => { if (!StartsWithWindows()) ToggleStartWithWindows(); Changed?.Invoke(); }));
        return steps;
    }

    /// Done or skipped: it doesn't come back. The menu has the same steps.
    public void FinishWelcome()
    {
        Settings.Value.Welcomed = true;
        Settings.Save();
        Changed?.Invoke();
    }
}
