using System.Text.Json.Nodes;

namespace LpcFlashEmu;

static class Program
{
    const string Help = """
        lpcflashemu - BIOS flash emulator on a Tang Nano 9K

        Usage: lpcflashemu <command> [options]

          load <file>    put a BIOS image into the emulator, check it and start answering the motherboard
          save <file>    copy the image from the emulator into a file (--force: replace the file)
          on, off        answer the motherboard, or only listen
          status         state of the emulator and of the motherboard
          log            the last boot: POST codes, resets, flash operations
            --follow       show new events as they come, until Ctrl+C or --timeout
            --all          with --follow: every bus cycle, not only events
          wait [code]    wait for a new POST code: the given one (hexadecimal), or any

        Options:
          --timeout <s>  how long wait (default 60) or log --follow may take, in seconds
          --port <name>  serial port of the board, for example COM7; found automatically if there is one board
          --json         output for programs

        Exit codes: 0 = done, 1 = the answer is no (time-out, bad image), 2 = wrong command line, 3 = no connection
        """;

    static int Main(string[] args)
    {
        if (args.Length == 0 || args.Any(a => a is "--help" or "-h" or "/?" or "help"))
        {
            Console.WriteLine(Help);
            return args.Length == 0 ? 2 : 0;
        }
        if (args is ["--version"])
        {
            Console.WriteLine(typeof(Program).Assembly.GetName().Version?.ToString(3));
            return 0;
        }
        using var stop = new CancellationTokenSource();
        Console.CancelKeyPress += (_, e) => { e.Cancel = true; stop.Cancel(); };   // let the command end properly
        return Run(args, SerialLink.Connect, Console.Out, Console.Error, stop.Token);
    }

    /// <summary>Everything except the console and the serial port, for the tests.</summary>
    internal static int Run(string[] args, Func<string?, Emulator> connect, TextWriter output, TextWriter error, CancellationToken stop)
    {
        bool json = args.Contains("--json");
        int Fail(int code, string message)
        {
            if (json) output.WriteLine(Commands.ToText(new JsonObject { ["error"] = message }));
            else error.WriteLine(message);
            return code;
        }

        try
        {
            var arguments = new Arguments(args);
            return new Commands(arguments, connect, output, stop).Run();
        }
        catch (UsageException e) { return Fail(2, e.Message + " See lpcflashemu --help."); }
        catch (NoException e) { return Fail(1, e.Message); }
        catch (LinkException e) { return Fail(3, e.Message); }
        // A file cannot be read or written, or its name is not valid
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException) { return Fail(1, e.Message); }
    }
}
