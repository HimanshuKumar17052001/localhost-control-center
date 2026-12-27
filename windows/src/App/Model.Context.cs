namespace Lcc.App;

/// Switching the kubectl context, and toasts before AWS credentials run out.
sealed partial class Model
{
    readonly AwsAlerts awsAlerts = new();

    /// The contexts of the kubeconfig, for Switch; read when the list opens.
    public List<KubeContext> Contexts { get; private set; } = [];
    public bool IsSwitching { get; private set; }

    public async Task ReadContexts()
    {
        try { Contexts = await Task.Run(() => Lcc.Kube.Load(Lcc.Kube.Paths(UserVariables.Get("KUBECONFIG"), Folders.Home))?.Contexts ?? []); }
        catch (Exception) { Contexts = []; }
        Changed?.Invoke();
    }

    public async void SwitchContext(string name)
    {
        if (IsSwitching) return;
        IsSwitching = true;
        Changed?.Invoke();
        try { Notice = await KubeSwitch.To(name, UserVariables.Get("KUBECONFIG"), System.IO.Path.Combine(dataFolder, "guard")); }
        finally { IsSwitching = false; }
        await ReadContext();
        Changed?.Invoke();
    }

    /// Every read: the time passes even when the files don't change.
    void TickAws()
    {
        if (awsAlerts.Tick(Cloud, DateTime.UtcNow) is { } toast) Say(toast);
    }

    /// The terminal or editor an agent runs in comes to the front, as on the Mac. Only
    /// brought forward: nothing is typed or run there.
    public void ShowAgent(AgentProcess agent)
    {
        if (!Native.ShowWindowOf(Lcc.Agents.Ancestors(agent.Pid))) { Notice = $"{agent.Name}'s window was not found. It may run in a window on another desktop, or with no window."; Changed?.Invoke(); }
    }
}
