namespace Lcc;

/// A row of the Ports section: one port, or every port of a program that has several
/// ("node · 3 ports"), as on the Mac (PortListing.swift).
public sealed record PortItem(string Name, List<Listener> Ports)
{
    public bool IsGroup => Ports.Count > 1;
    /// ":3000 :3001 :9229".
    public string PortsLabel => string.Join(" ", Ports.Select(port => $":{port.Port}"));
}

public static class PortListing
{
    /// Well-known and low ports first; ephemeral ones and those only this PC reaches later.
    public static List<Listener> Sorted(IEnumerable<Listener> ports) =>
        ports.OrderBy(port => port.IsEphemeral).ThenBy(port => port.Loopback).ThenBy(port => port.Port).ThenBy(port => port.Pid).ToList();

    /// Sorted rows; a program with more than one port becomes one row, where its first
    /// port would sort. Programs are told apart by name, as Windows shows them.
    public static List<PortItem> Items(IEnumerable<Listener> ports)
    {
        var ordered = Sorted(ports);
        var byName = ordered.GroupBy(port => port.Program, StringComparer.OrdinalIgnoreCase).ToDictionary(group => group.Key, group => group.ToList(), StringComparer.OrdinalIgnoreCase);
        var placed = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var items = new List<PortItem>();
        foreach (var port in ordered)
            if (placed.Add(port.Program)) items.Add(new PortItem(port.Program, byName[port.Program]));
        return items;
    }

    /// "45 s", "12 min", "3 hours", "2 days": how long a program has run.
    public static string Age(TimeSpan time)
    {
        if (time.TotalSeconds < 1) return "0 s";
        if (time.TotalMinutes < 1) return $"{(int)time.TotalSeconds} s";
        if (time.TotalHours < 1) return $"{(int)time.TotalMinutes} min";
        if (time.TotalDays < 1) return (int)time.TotalHours == 1 ? "1 hour" : $"{(int)time.TotalHours} hours";
        return (int)time.TotalDays == 1 ? "1 day" : $"{(int)time.TotalDays} days";
    }

    /// "just now", "5 min ago", "2 hours ago", "yesterday", "3 days ago".
    public static string Ago(TimeSpan time)
    {
        if (time.TotalMinutes < 1) return "just now";
        if (time.TotalHours < 1) return $"{(int)time.TotalMinutes} min ago";
        if (time.TotalDays < 1) return (int)time.TotalHours == 1 ? "1 hour ago" : $"{(int)time.TotalHours} hours ago";
        return (int)time.TotalDays == 1 ? "yesterday" : $"{(int)time.TotalDays} days ago";
    }
}
