namespace Lcc.App;

/// A profile the hook's line can go in, what it says now, and why its shell would not run
/// the hook (its execution policy), when it wouldn't.
sealed record HookTarget(ProfileTarget Target, ProfileState State, string? Blocked, bool PolicyKnown)
{
    /// The line can go in, or a missing profile can be made with it: only once its shell
    /// said that it runs scripts. A policy that could not be asked may be AllSigned.
    public bool CanAdd => PolicyKnown && Blocked is null && State.Status is ProfileStatus.Missing or ProfileStatus.NotSetUp;
}

/// Commands typed in the user's own PowerShell windows, which the hook (lcc.ps1) reports:
/// the last 25, in memory only, and a toast for each, as on the Mac.
sealed partial class Model
{
    public const int MaxCommands = 25;

    CommandEventServer? shellEvents;
    string hookFolder = "";
    bool readsHook, asksAgain;
    /// Execution policies, once asked: they rarely change, and asking takes a shell a moment.
    readonly Dictionary<string, string?> policies = new(StringComparer.OrdinalIgnoreCase);

    /// Newest first.
    public List<CommandEvent> Commands { get; } = [];
    /// Why the app can't listen for them.
    public string? CommandsProblem { get; private set; }
    /// The newest shell's AWS_PROFILE and KUBECONFIG, once one has reported.
    public ShellEnvEvent? ShellEnv { get; private set; }
    /// When a shell last reported since the app started.
    public DateTime? HookReported { get; private set; }
    /// The profiles and what they say about the hook. Empty until read.
    public List<HookTarget> Hook { get; private set; } = [];
    /// Policies are being asked for.
    public bool ChecksHook { get; private set; }
    public string HookLine => ShellHook.ProfileLine(hookFolder);
    public bool HookIsSetUp => Hook.Any(item => item.State.Status == ProfileStatus.SetUp);
    /// A failure shorter than the hook's threshold, sent only because the command may hold
    /// a port: it matters only if that port is taken.
    public event Action<CommandEvent>? QuickFailure;

    /// Writes the hook where the profile's line looks for it, and listens.
    void StartCommands(string folder)
    {
        hookFolder = folder;
        ShellHook.Install(folder);
        shellEvents = new CommandEventServer(folder, item => dispatcher.BeginInvoke(() => Received(item)));
        CommandsProblem = shellEvents.Start();
        dispatcher.BeginInvoke(() => _ = ReadHook(false));
    }

    void StopCommands() => shellEvents?.Dispose();

    /// Back after a new version that did not start: the hook finds this one's pipe again.
    public void ResumeCommands() => shellEvents?.WriteName();

    void Received(object item)
    {
        HookReported = DateTime.Now;
        if (item is ShellEnvEvent env)
        {
            if (env != ShellEnv) { ShellEnv = env; Changed?.Invoke(); }
            return;
        }
        if (item is not CommandEvent command) return;
        if (command.Quick) { QuickFailure?.Invoke(command); SayFinished(command, null); return; }
        Commands.Insert(0, command);
        if (Commands.Count > MaxCommands) Commands.RemoveRange(MaxCommands, Commands.Count - MaxCommands);
        SayFinished(command, CommandEventReader.Toast(command));
        Changed?.Invoke();
    }

    public void ClearCommands()
    {
        Commands.Clear();
        Changed?.Invoke();
    }

    /// In a new terminal window, in its folder. A command that may change a cluster is
    /// offered for copying only, and Terminal.Open refuses it as well.
    public void RerunCommand(CommandEvent command)
    {
        if (command.ChangesCluster) { Notice = "Copy this command and check the cluster in your terminal before running it."; Changed?.Invoke(); return; }
        RunInTerminal(command.Command, command.Folder is { } folder && Folders.Exists(folder) ? folder : Folders.Home);
    }

    /// Reads the profiles again, off the window's thread; with `askPolicies`, also asks each
    /// shell for its execution policy, which takes a moment.
    public async Task ReadHook(bool askPolicies)
    {
        // Asked for policies while a read runs: after it, not never.
        if (readsHook) { asksAgain |= askPolicies; return; }
        readsHook = true;
        if (askPolicies) { ChecksHook = true; Changed?.Invoke(); }
        var line = HookLine;
        var known = new Dictionary<string, string?>(policies, StringComparer.OrdinalIgnoreCase);
        try
        {
            var (targets, asked) = await Task.Run(() =>
            {
                var asked = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase);
                var list = ShellHook.Targets().Select(target =>
                {
                    string? policy = null;
                    if (askPolicies && !known.TryGetValue(target.Program, out policy)) asked[target.Program] = policy = ShellHook.Policy(target.Program);
                    else known.TryGetValue(target.Program, out policy);
                    var blocked = ShellHook.Blocks(target.Shell, policy) ?? (askPolicies && policy is null ? $"It could not be asked which scripts {target.Shell} runs here, so it is left out." : null);
                    return new HookTarget(target, ProfileEditor.State(target.Path, line), blocked, policy is not null);
                }).ToList();
                return (list, asked);
            });
            // One that could not be asked is asked again next time.
            foreach (var (program, policy) in asked) if (policy is not null) policies[program] = policy;
            Hook = targets;
        }
        // Only something more to show: the rest of the panel must not fail for it.
        catch (Exception) { }
        finally { (readsHook, ChecksHook) = (false, false); }
        Changed?.Invoke();
        if (asksAgain) { asksAgain = false; await ReadHook(true); }
    }

    /// Adds the line to every profile it can go in, after a copy of each was saved. With
    /// `replacing`, lines that only mention the hook are taken out first: the user saw them.
    public async Task AddHook(bool replacing)
    {
        var line = HookLine;
        var done = new List<string>();
        foreach (var item in Hook)
        {
            bool other = item.State.Status == ProfileStatus.OtherLine && replacing && item.Blocked is null && item.PolicyKnown;
            if (!item.CanAdd && !other) continue;
            try
            {
                var copy = await Task.Run(() => ProfileEditor.Add(item.Target.Path, line, other));
                done.Add(copy is null ? $"made {Folders.Short(item.Target.Path)}" : $"added it to {Folders.Short(item.Target.Path)} (a copy is in {System.IO.Path.GetFileName(copy)})");
            }
            catch (ProfileException error) { done.Add(error.Message); }
        }
        Notice = done.Count == 0 ? "Nothing was changed." : $"PowerShell hook: {string.Join("; ", done)}. Open a new PowerShell window: a command that runs 10 seconds or more shows a toast when it ends.";
        await ReadHook(false);
    }

    /// Takes the line out of every profile that has it, after a copy of each was saved.
    public async Task RemoveHook()
    {
        var line = HookLine;
        var done = new List<string>();
        foreach (var item in Hook.Where(item => item.State.Status == ProfileStatus.SetUp))
        {
            try
            {
                var copy = await Task.Run(() => ProfileEditor.Remove(item.Target.Path, line));
                done.Add($"took it out of {Folders.Short(item.Target.Path)} (a copy is in {System.IO.Path.GetFileName(copy)})");
            }
            catch (ProfileException error) { done.Add(error.Message); }
        }
        Notice = done.Count == 0 ? "No profile has the hook's line." : $"PowerShell hook: {string.Join("; ", done)}. Windows that are open keep it until they close.";
        await ReadHook(false);
    }
}
