namespace Lcc;

/// The user's environment variables as they are now. A program started at sign-in keeps the
/// ones of that moment; the user's own, which System Properties changes, are read again.
public static class UserVariables
{
    public static string? Get(string name)
    {
        var value = Environment.GetEnvironmentVariable(name, EnvironmentVariableTarget.User);
        if (string.IsNullOrWhiteSpace(value)) value = Environment.GetEnvironmentVariable(name);
        return string.IsNullOrWhiteSpace(value) ? null : Environment.ExpandEnvironmentVariables(value.Trim());
    }
}
