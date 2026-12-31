using System.Text.Json.Serialization;

namespace Portside.Core.Models;

public sealed class PortsideException : Exception
{
    public PortsideException(string message) : base(message) { }
}

public sealed record Service
{
    [JsonPropertyName("id")]
    public Guid Id { get; init; } = Guid.NewGuid();

    [JsonPropertyName("name")]
    public string Name { get; init; } = string.Empty;

    [JsonPropertyName("project")]
    public string Project { get; init; } = string.Empty;

    [JsonPropertyName("folder")]
    public string Folder { get; init; } = string.Empty;

    [JsonPropertyName("command")]
    public string Command { get; init; } = string.Empty;

    [JsonPropertyName("port")]
    public int Port { get; init; }

    [JsonIgnore]
    public Uri Url => new($"http://localhost:{Port}");

    [JsonIgnore]
    public string ShortFolder => AbbreviateHome(Folder);

    [JsonIgnore]
    public string Runtime
    {
        get
        {
            var cmd = Command.ToLowerInvariant();
            if (cmd.Contains("flask")) return "Flask";
            if (cmd.Contains("vite")) return "Vite";
            if (cmd.Contains("pnpm")) return "pnpm";
            if (cmd.Contains("npm") || cmd.Contains("node")) return "Node.js";
            if (cmd.Contains("python") || cmd.Contains("uvicorn")) return "Python";
            return "Shell";
        }
    }

    public Service Validated(IReadOnlyList<Service> others)
    {
        var name = Name.Trim();
        var project = Project.Trim();
        var command = Command.Trim();
        var folder = ExpandHome(Folder.Trim());

        if (string.IsNullOrEmpty(name) || string.IsNullOrEmpty(command) || string.IsNullOrEmpty(project))
            throw new PortsideException("Enter a name, project and start command.");

        if (string.IsNullOrEmpty(folder) || !Path.IsPathFullyQualified(folder) || !Directory.Exists(folder))
            throw new PortsideException("Choose an existing project folder.");

        var normalizedFolder = Path.GetFullPath(folder).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        if (normalizedFolder.Length == 2 && normalizedFolder[1] == ':')
            normalizedFolder += Path.DirectorySeparatorChar;

        if (Port is < 1 or > 65535)
            throw new PortsideException("Use a port between 1 and 65535.");

        var duplicate = others.FirstOrDefault(s => s.Id != Id && s.Port == Port);
        if (duplicate is not null)
            throw new PortsideException($"Port {Port} is already saved for {duplicate.Name}.");

        return this with
        {
            Name = name,
            Project = project,
            Command = command,
            Folder = normalizedFolder
        };
    }

    public static string ExpandHome(string path)
    {
        if (string.IsNullOrEmpty(path)) return path;
        var expanded = Environment.ExpandEnvironmentVariables(path);
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        if (expanded == "~") return home;
        if (expanded.StartsWith("~/") || expanded.StartsWith("~\\"))
            return Path.Combine(home, expanded[2..]);
        return expanded;
    }

    public static string AbbreviateHome(string path)
    {
        if (string.IsNullOrEmpty(path)) return path;
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
            .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        if (string.Equals(path, home, StringComparison.OrdinalIgnoreCase))
            return "~";
        if (path.StartsWith(home + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            return "~" + path[home.Length..];
        return path;
    }
}
