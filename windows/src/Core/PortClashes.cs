namespace Lcc;

/// The listener that held a port a failed command wanted.
public sealed record PortClash(PortHint Hint, Listener Holder);

/// Finds why a command failed when its port was taken, as on the Mac (PortClashFinder.swift).
public static class PortClashes
{
    /// The first hint whose port is held by a process that ran before the command started:
    /// one that started later is the command's own, or came since, and is not why. A holder
    /// whose start can't be read (another user's) counts.
    public static PortClash? Find(IReadOnlyList<PortHint> hints, IEnumerable<Listener> ports, DateTime startedUtc, int ownPid)
    {
        var list = ports.ToList();
        foreach (var hint in hints)
            foreach (var holder in list.Where(port => port.Port == hint.Port && port.Pid != ownPid).OrderBy(port => port.Pid))
            {
                if (holder.Started is { } started && started.ToUniversalTime() >= startedUtc) continue;
                return new PortClash(hint, holder);
            }
        return null;
    }

    /// "Port 3000 is in use" / "python, running 2 days". The folder is left out: a toast can
    /// be seen by anyone who sees the screen, the panel says it.
    public static Toast Toast(PortClash clash, int code, DateTime nowUtc)
    {
        var (port, holder) = (clash.Hint.Port, clash.Holder);
        var name = holder.Program.Length > 24 ? holder.Program[..23] + "…" : holder.Program;
        var age = holder.Started is { } started ? $", running {PortListing.Age(nowUtc - started.ToUniversalTime())}" : "";
        var (title, detail) = holder.Owner switch
        {
            Owner.System => ($"Port {port} is used by Windows", $"{name}, not your app"),
            Owner.Runtime => ($"Port {port} is in use", "Docker's port forwarder: a container has it"),
            Owner.Other => ($"Port {port} is in use", $"{name}{age}, run by another user"),
            _ when clash.Hint.IsNamed => ($"Port {port} is in use", $"{name}{age}"),
            _ => ($"Port {port} may be why this failed", $"Held by {name}{age}"),
        };
        return new Toast(title, $"exit {code}", detail, ToastKind.Failed, Section: "Ports");
    }
}
