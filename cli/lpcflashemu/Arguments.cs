namespace LpcFlashEmu;

/// <summary>The command line is wrong. Exit code 2.</summary>
sealed class UsageException(string message) : Exception(message);

/// <summary>The parsed command line: one command, at most one value, options anywhere.</summary>
sealed class Arguments
{
    // Command -> (its value: "" none, "<x>" required, "[x]" optional; its options besides the common ones)
    static readonly Dictionary<string, (string Value, string[] Options)> Commands = new()
    {
        ["load"] = ("<file>", []),
        ["save"] = ("<file>", ["--force"]),
        ["on"] = ("", []),
        ["off"] = ("", []),
        ["status"] = ("", []),
        ["log"] = ("", ["--follow", "--all", "--timeout"]),
        ["wait"] = ("[code]", ["--timeout"]),
    };
    static readonly string[] Common = ["--port", "--json"];
    static readonly string[] WithValue = ["--port", "--timeout"];

    readonly Dictionary<string, string> _options = [];

    public string Command { get; }
    public string? Value { get; }

    public bool Has(string option) => _options.ContainsKey(option);
    public string? Port => _options.GetValueOrDefault("--port");
    public bool Json => Has("--json");

    /// <summary>--timeout in seconds, or null.</summary>
    public double? Timeout { get; }

    public Arguments(string[] args)
    {
        var words = new List<string>();
        for (int i = 0; i < args.Length; i++)
        {
            string arg = args[i];
            if (!arg.StartsWith("--")) { words.Add(arg); continue; }
            string value = "";
            if (arg.IndexOf('=') is > 0 and var equals) (arg, value) = (arg[..equals], arg[(equals + 1)..]);
            else if (WithValue.Contains(arg) && i + 1 < args.Length) value = args[++i];
            if (WithValue.Contains(arg) == (value == ""))
                throw new UsageException(value == "" ? $"{arg} needs a value." : $"{arg} takes no value.");
            _options[arg] = value;
        }

        if (words.Count == 0) throw new UsageException("No command given.");
        Command = words[0];
        if (!Commands.TryGetValue(Command, out var spec)) throw new UsageException($"Unknown command: {Command}");
        foreach (string option in _options.Keys)
            if (!Common.Contains(option) && !spec.Options.Contains(option))
                throw new UsageException($"Unknown option for {Command}: {option}");
        if (words.Count > (spec.Value == "" ? 1 : 2)) throw new UsageException($"Too many arguments: {words[^1]}");
        if (words.Count == 1 && spec.Value.StartsWith('<')) throw new UsageException($"{Command} needs {spec.Value}.");
        Value = words.ElementAtOrDefault(1);

        if (_options.TryGetValue("--timeout", out string? text))
            Timeout = double.TryParse(text, out double seconds) && seconds is > 0 and < 1e6
                ? seconds : throw new UsageException($"--timeout needs a number of seconds, not {text}.");
    }
}
