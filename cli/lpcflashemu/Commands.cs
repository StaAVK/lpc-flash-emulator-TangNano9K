using System.Buffers;
using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace LpcFlashEmu;

/// <summary>The command worked, but the answer is no. Exit code 1.</summary>
sealed class NoException(string message) : Exception(message);

/// <summary>The commands of the tool. Each connects, does one thing and ends.</summary>
sealed class Commands(Arguments arguments, Func<string?, Emulator> connect, TextWriter output, CancellationToken stop)
{
    /// <summary>
    /// One line per object, and no \u0027 for an apostrophe. Only ASCII: other letters, for example in a path, become
    /// \uXXXX, so that the code page of the console does not matter.
    /// </summary>
    internal static string ToText(JsonObject json)
    {
        var buffer = new ArrayBufferWriter<byte>();
        using (var writer = new Utf8JsonWriter(buffer, new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping }))
            json.WriteTo(writer);
        string text = Encoding.UTF8.GetString(buffer.WrittenSpan);
        return string.Concat(text.Select(c => c < 0x80 ? c.ToString() : $"\\u{(int)c:X4}"));
    }

    const int PollMs = 20;

    public int Run() => arguments.Command switch
    {
        "load" => Load(arguments.Value!),
        "save" => Save(arguments.Value!),
        "on" => On(),
        "off" => Off(),
        "status" => ShowStatus(),
        "log" => arguments.Has("--follow") ? Follow() : ShowLastBoot(),
        _ => Wait(arguments.Value),
    };

    /// <summary>Prints the result: JSON with --json, otherwise the text.</summary>
    void Print(string text, JsonObject json) => output.WriteLine(arguments.Json ? ToText(json) : text);

    /// <summary>A smaller BIOS goes to the end of the flash, where the processor starts; the rest is empty (FF).</summary>
    internal static byte[] MakeImage(byte[] file)
    {
        if (file.Length == 0) throw new NoException("The file is empty.");
        if (file.Length > Emulator.ImageSize)
            throw new NoException($"The file has {file.Length} bytes, but the emulated chip holds only {Emulator.ImageSize} (512 KB).");
        var image = new byte[Emulator.ImageSize];
        Array.Fill(image, (byte)0xFF);
        file.CopyTo(image, image.Length - file.Length);
        return image;
    }

    int Load(string path)
    {
        byte[] file = File.ReadAllBytes(path);
        byte[] image = MakeImage(file);
        using var emulator = connect(arguments.Port);
        emulator.SetMode(Mode.NoMemory);                      // the motherboard must not see half an image
        emulator.WriteImage(image);
        byte[] back = emulator.ReadImage();
        int wrong = image.Zip(back).Count(pair => pair.First != pair.Second);
        if (wrong > 0) throw new NoException($"The image in the emulator is wrong in {wrong} bytes. The emulator is off. Try again.");
        emulator.SetMode(Mode.NoMemory | Mode.ImageLoaded | Mode.Reply);

        int start = image.Length - file.Length;
        Print($"Loaded {file.Length} bytes" + (start > 0 ? $" at {start:X5}, the rest is empty" : "") +
              ", checked. The emulator answers the motherboard.",
              new JsonObject { ["loaded"] = file.Length, ["address"] = $"{start:X5}", ["verified"] = true, ["answering"] = true });
        return 0;
    }

    int Save(string path)
    {
        if (File.Exists(path) && !arguments.Has("--force"))
            throw new NoException($"{path} exists. Choose another name, or add --force to replace it.");
        using var emulator = connect(arguments.Port);
        RequireImage(emulator);
        byte[] image = emulator.ReadImage();
        File.WriteAllBytes(path, image);
        Print($"Saved {image.Length} bytes to {path}.", new JsonObject { ["saved"] = image.Length, ["file"] = path });
        return 0;
    }

    static Mode RequireImage(Emulator emulator)
    {
        Mode mode = emulator.GetStatus().Mode;
        return mode.HasFlag(Mode.ImageLoaded) ? mode
            : throw new NoException("There is no image in the emulator: it is lost when the board loses power. Use lpcflashemu load <file>.");
    }

    int On()
    {
        using var emulator = connect(arguments.Port);
        RequireImage(emulator);
        emulator.SetMode(Mode.NoMemory | Mode.ImageLoaded | Mode.Reply);
        Print("The emulator answers the motherboard.", new JsonObject { ["answering"] = true });
        return 0;
    }

    int Off()
    {
        using var emulator = connect(arguments.Port);
        emulator.SetMode(Mode.NoMemory | emulator.GetStatus().Mode & Mode.ImageLoaded);
        Print("The emulator only listens.", new JsonObject { ["answering"] = false });
        return 0;
    }

    int ShowStatus()
    {
        using var emulator = connect(arguments.Port);
        var status = emulator.GetStatus();
        bool loaded = status.Mode.HasFlag(Mode.ImageLoaded), answering = status.Mode.HasFlag(Mode.Reply);
        bool changed = loaded && emulator.ImageChanged();
        string board = !status.BoardOn ? "off" : status.BoardInReset ? "in reset" : "on";
        string? post = LastPost(emulator);
        Print($"""
               Port:            {emulator.Port}
               Image:           {(!loaded ? "none, use lpcflashemu load <file>" : changed ? "changed by the motherboard since the last load" : "loaded")}
               Emulator:        {(answering ? "answers the motherboard" : "only listens")}
               Motherboard:     {board}
               Last POST code:  {post ?? "none"}
               Wait states:     {status.MaxWaits} at most since the last reset{(status.LateReads == 0 ? "" : $", {status.LateReads} READS CAME TOO LATE")}
               """,
              new JsonObject
              {
                  ["port"] = emulator.Port, ["image_loaded"] = loaded, ["image_changed"] = changed, ["answering"] = answering,
                  ["motherboard"] = board, ["last_post"] = post, ["wait_states"] = status.MaxWaits, ["late_reads"] = status.LateReads,
              });
        return 0;
    }

    static string? LastPost(Emulator emulator)
    {
        var codes = LogReader.ReadAll(emulator).Where(e => e.IsPost).ToList();
        return codes.Count == 0 ? null : $"{codes[^1].Data:X2}";
    }

    /// <summary>
    /// After power-up the FPGA logs memory cycles too, and a log --follow --all that was killed leaves it so. They
    /// would push the events out of the log.
    /// </summary>
    static void LogEventsOnly(Emulator emulator)
    {
        Mode mode = emulator.GetStatus().Mode, wanted = mode & ~Mode.AllIo | Mode.NoMemory;
        if (mode != wanted) emulator.SetMode(wanted);
    }

    int ShowLastBoot()
    {
        if (arguments.Has("--all") || arguments.Timeout != null)
            throw new UsageException("--all and --timeout need --follow.");
        using var emulator = connect(arguments.Port);
        LogEventsOnly(emulator);
        var events = LogReader.ReadAll(emulator).Where(e => e.IsEvent).ToList();
        int resets = events.Count(e => e.IsReset);
        int start = Math.Max(events.FindLastIndex(e => e.IsReset), 0);
        var boot = events[start..];

        if (arguments.Json)
        {
            var list = new JsonArray();
            foreach (var e in boot) list.Add((JsonNode)e.ToJson());
            Print("", new JsonObject { ["complete"] = resets > 0, ["earlier_resets"] = Math.Max(resets - 1, 0), ["events"] = list });
            return 0;
        }
        if (boot.Count == 0) output.WriteLine("The log is empty.");
        else if (resets == 0) output.WriteLine("(the beginning of this boot is no longer in the log)");
        else if (resets > 1) output.WriteLine($"({resets - 1} earlier resets in the log)");

        var codes = new List<string>();                       // POST codes in a row share a line
        void PrintCodes()
        {
            if (codes.Count > 0) output.WriteLine("POST " + string.Join(' ', codes));
            codes.Clear();
        }
        foreach (var e in boot)
        {
            if (!e.IsPost || codes.Count == 16) PrintCodes();
            if (e.IsPost) codes.Add($"{e.Data:X2}");
            else output.WriteLine(e);
        }
        PrintCodes();
        return 0;
    }

    /// <summary>Calls <paramref name="handle"/> with the new entries until it returns true (result: true), or until the time-out or Ctrl+C.</summary>
    bool Watch(Emulator emulator, double? timeout, Func<List<LogEntry>, int, bool> handle)
    {
        var reader = new LogReader(emulator);
        var clock = Stopwatch.StartNew();
        while (true)
        {
            bool last = stop.IsCancellationRequested || clock.Elapsed.TotalSeconds >= timeout;
            var (entries, lost) = reader.Read();
            if (handle(entries, lost)) return true;
            if (last) return false;
            stop.WaitHandle.WaitOne(PollMs);
        }
    }

    int Follow()
    {
        using var emulator = connect(arguments.Port);
        bool all = arguments.Has("--all");
        LogEventsOnly(emulator);
        Mode mode = emulator.GetStatus().Mode;
        if (all) emulator.SetMode(mode & ~Mode.NoMemory | Mode.AllIo);
        try
        {
            Watch(emulator, arguments.Timeout, (entries, lost) =>
            {
                string time = DateTime.Now.ToString("HH:mm:ss.fff", CultureInfo.InvariantCulture);
                if (lost > 0) Print($"{time}  ({lost} entries lost)", new JsonObject { ["time"] = time, ["kind"] = "lost", ["count"] = lost });
                foreach (var e in entries.Where(e => all || e.IsEvent))
                {
                    var json = e.ToJson();
                    json.Insert(0, "time", time);
                    Print($"{time}  {e}", json);
                }
                output.Flush();
                return false;
            });
        }
        finally
        {
            if (all) emulator.SetMode(mode);
        }
        return 0;
    }

    int Wait(string? text)
    {
        byte wanted = 0;
        if (text != null)
        {
            string digits = text.StartsWith("0x", StringComparison.OrdinalIgnoreCase) ? text[2..] : text;
            if (!byte.TryParse(digits, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out wanted))
                throw new UsageException($"{text} is not a POST code: use two hexadecimal digits, for example 2A.");
        }
        double timeout = arguments.Timeout ?? 60;
        using var emulator = connect(arguments.Port);
        LogEventsOnly(emulator);
        string? before = LastPost(emulator);
        var clock = Stopwatch.StartNew();
        var codes = new List<string>();
        bool found = Watch(emulator, timeout, (entries, _) =>
        {
            foreach (var e in entries.Where(e => e.IsPost))
            {
                codes.Add($"{e.Data:X2}");
                if (text == null || e.Data == wanted) return true;
            }
            return false;
        });

        double seconds = Math.Round(clock.Elapsed.TotalSeconds, 1);
        string goal = text == null ? "a POST code" : $"POST code {wanted:X2}";
        string message;
        if (found) message = $"POST {codes[^1]} after {seconds.ToString(CultureInfo.InvariantCulture)} s";
        else
        {
            string reason = codes.Count > 0 ? $"{codes.Count} other codes came, the last one is {codes[^1]}."
                : !emulator.GetStatus().BoardOn ? "The motherboard is off."
                : before != null ? $"No new codes came. The last one, before this command, was {before}."
                : "No codes came.";
            message = (stop.IsCancellationRequested ? $"Stopped before {goal} came. "
                : $"No {goal[(text == null ? 2 : 0)..]} in {timeout.ToString(CultureInfo.InvariantCulture)} s. ") + reason;
        }
        var list = new JsonArray();
        foreach (string code in codes) list.Add((JsonNode)code);
        Print(message, new JsonObject { ["found"] = found, ["seconds"] = seconds, ["codes"] = list, ["message"] = message });
        return found ? 0 : 1;
    }
}
