using System.Text.Json.Nodes;

namespace LpcFlashEmu.Tests;

public sealed class CommandTests : IDisposable
{
    readonly FakeBoard _board = new();
    readonly string _folder = Directory.CreateTempSubdirectory("lpcflashemu").FullName;
    readonly CancellationTokenSource _stop = new();

    public void Dispose() => Directory.Delete(_folder, recursive: true);

    (int Code, string Output, string Error) Run(params string[] args)
    {
        var (output, error) = (new StringWriter(), new StringWriter());
        int code = Program.Run(args, port => new Emulator(_board, port ?? "COM9"), output, error, _stop.Token);
        return (code, output.ToString().TrimEnd(), error.ToString().TrimEnd());
    }

    JsonNode RunJson(int code, params string[] args)
    {
        var result = Run([.. args, "--json"]);
        Assert.Equal((code, ""), (result.Code, result.Error));
        return JsonNode.Parse(Assert.Single(result.Output.Split(Environment.NewLine)))!;
    }

    string MakeFile(int size, string name = "bios.bin")
    {
        var data = new byte[size];
        new Random(size).NextBytes(data);
        string path = Path.Combine(_folder, name);
        File.WriteAllBytes(path, data);
        return path;
    }

    // ---- load, save, on, off ----

    [Fact]
    public void Load_WritesTheImageAndAnswers()
    {
        string file = MakeFile(512 * 1024);
        Assert.Equal(0, Run("load", file).Code);
        Assert.Equal(File.ReadAllBytes(file), _board.Image);
        Assert.Equal([0x04, 0x15], _board.Modes);             // off while loading, then answering
        Assert.True(_board.Disposed);
    }

    [Fact]
    public void Load_SmallerFileGoesToTheEnd()
    {
        string file = MakeFile(256 * 1024);
        var json = RunJson(0, "load", file);
        Assert.Equal("40000", (string)json["address"]!);
        Assert.All(_board.Image[..0x40000], b => Assert.Equal(0xFF, b));
        Assert.Equal(File.ReadAllBytes(file), _board.Image[0x40000..]);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(512 * 1024 + 1)]
    public void Load_RefusesABadSizeBeforeTouchingTheBoard(int size)
    {
        Assert.Equal(1, Run("load", MakeFile(size)).Code);
        Assert.Empty(_board.Modes);
    }

    [Fact]
    public void Load_MissingFile() => Assert.Equal(1, Run("load", Path.Combine(_folder, "none.bin")).Code);

    [Fact]
    public void ABadFileName_IsExitCode1()
    {
        Assert.Equal(1, Run("load", "").Code);
        Run("load", MakeFile(512 * 1024));                    // without an image save would not get as far as the file
        Assert.Equal(1, Run("save", "", "--force").Code);
    }

    [Fact]
    public void Json_IsPureAscii()
    {
        string path = Path.Combine(_folder, "\u043D\u0435\u0442 'x'.bin");
        string text = Run("load", path, "--json").Output;
        Assert.All(text, c => Assert.True(c < 0x80));
        Assert.Contains("'x'", text);
        Assert.Contains(path, (string)JsonNode.Parse(text)!["error"]!);
    }

    [Fact]
    public void Load_BadMemoryLeavesTheEmulatorOff()
    {
        _board.BadMemory = true;
        var result = Run("load", MakeFile(512 * 1024));
        Assert.Equal(1, result.Code);
        Assert.Contains("wrong in 1 bytes", result.Error);
        Assert.Equal(0x04, _board.Mode);
    }

    [Fact]
    public void Save_WritesTheImage_AndReplacesAFileOnlyWithForce()
    {
        Run("load", MakeFile(512 * 1024));
        string target = Path.Combine(_folder, "out.bin");
        Assert.Equal(0, Run("save", target).Code);
        Assert.Equal(_board.Image, File.ReadAllBytes(target));
        _board.Image[5] ^= 1;
        Assert.Equal(1, Run("save", target).Code);
        Assert.NotEqual(_board.Image, File.ReadAllBytes(target));
        Assert.Equal(0, Run("save", target, "--force").Code);
        Assert.Equal(_board.Image, File.ReadAllBytes(target));
    }

    [Fact]
    public void WithoutAnImage_OnAndSaveAreRefused()
    {
        string target = Path.Combine(_folder, "out.bin");
        Assert.Equal(1, Run("on").Code);
        Assert.Equal(1, Run("save", target).Code);
        Assert.False(File.Exists(target));
        Assert.Equal(0, _board.Mode);
    }

    [Fact]
    public void OnAndOff_KeepTheImage()
    {
        Run("load", MakeFile(512 * 1024));
        Assert.Equal(0, Run("off").Code);
        Assert.Equal(0x14, _board.Mode);
        Assert.Equal(0, Run("on").Code);
        Assert.Equal(0x15, _board.Mode);
    }

    [Fact]
    public void Off_WithoutAnImageDoesNotInventOne()
    {
        Assert.Equal(0, Run("off").Code);
        Assert.Equal(1, Run("on").Code);
    }

    // ---- status ----

    [Fact]
    public void Status_ShowsEverything()
    {
        Run("load", MakeFile(512 * 1024));
        _board.Post(0x26, 0x4E);
        _board.Changed = true;
        var json = RunJson(0, "status");
        Assert.Equal("""{"port":"COM9","image_loaded":true,"image_changed":true,"answering":true,"motherboard":"on","last_post":"4E","wait_states":5,"late_reads":0}""",
            json.ToJsonString());
        Assert.Contains("changed by the motherboard", Run("status").Output);
    }

    [Theory]
    [InlineData(0x00, "off")]
    [InlineData(0x40, "off")]
    [InlineData(0x80, "in reset")]
    [InlineData(0xC0, "on")]
    public void Status_Motherboard(byte state, string text)
    {
        _board.State1 = state;
        Assert.Equal(text, (string)RunJson(0, "status")["motherboard"]!);
    }

    // ---- log ----

    [Fact]
    public void Log_ShowsTheLastBoot()
    {
        _board.Reset(); _board.Post(1, 2);
        _board.Reset(); _board.Post(0xC1, 0x05); _board.Add(0xFFFA0000, 0x30, 0x41); _board.Add(0xFFFA0010, 0x5A, 0x40); _board.Post(0xFF);
        _board.Add(0xFFFFFFF0, 0xEA, 0x02);                   // a read: not an event
        var lines = Run("log").Output.Split(Environment.NewLine);
        Assert.Equal(["(1 earlier resets in the log)", "reset", "POST C1 05", "flash sector erase FFFA0000", "flash byte program FFFA0010", "POST FF"], lines);

        var json = RunJson(0, "log");
        Assert.Equal((true, 1, 6), ((bool)json["complete"]!, (int)json["earlier_resets"]!, json["events"]!.AsArray().Count));
        Assert.Equal("C1", (string)json["events"]![1]!["code"]!);
    }

    [Fact]
    public void Log_EmptyOrWithoutTheBeginning()
    {
        Assert.Equal("The log is empty.", Run("log").Output);
        _board.Reset();
        for (int i = 0; i < 600; i++) _board.Post((byte)i);
        var lines = Run("log").Output.Split(Environment.NewLine);
        Assert.Equal(1 + 512 / 16, lines.Length);
        Assert.StartsWith("(the beginning", lines[0]);
        Assert.EndsWith($" {599 & 0xFF:X2}", lines[^1]);
    }

    [Fact]
    public void Log_WorksWhenTheCounterWraps()
    {
        _board.LogCount = 65530;
        _board.Reset();
        for (int i = 0; i < 20; i++) _board.Post((byte)i);
        Assert.Equal(21, RunJson(0, "log")["events"]!.AsArray().Count);
    }

    [Fact]
    public void Log_StopsTheLoggingOfMemoryCycles()
    {
        Run("log");
        Assert.Equal(0x04, _board.Mode);
    }

    [Fact]
    public void Follow_ShowsNewEventsUntilTheTimeout()
    {
        _board.Post(0x11);                                    // before the command
        _board.OnStatus = n => { if (n == 6) { _board.Reset(); _board.Post(0x22); _board.Add(0xFFFFFFF0, 0xEA, 0x02); } };
        var result = Run("log", "--follow", "--timeout", "0.3");
        Assert.Equal(0, result.Code);
        Assert.Equal(["reset", "POST 22"], result.Output.Split(Environment.NewLine).Select(line => line[14..]));
    }

    [Fact]
    public void Follow_CountsLostEntries()
    {
        _board.OnStatus = n => { if (n == 6) for (int i = 0; i < 700; i++) _board.Post((byte)i); };
        var lines = Run("log", "--follow", "--timeout=0.2", "--json").Output.Split(Environment.NewLine).Select(l => JsonNode.Parse(l)!).ToList();
        Assert.Equal(("lost", 188), ((string)lines[0]["kind"]!, (int)lines[0]["count"]!));
        Assert.Equal(513, lines.Count);
    }

    [Fact]
    public void FollowAll_ShowsCyclesAndRestoresTheMode()
    {
        _board.Mode = 0x15;
        _board.OnStatus = n =>
        {
            if (n != 6) return;
            Assert.Equal(0x13, _board.Mode);
            _board.Add(0xFFFFFFF0, 0xEA, 0x02); _board.Add(0xFFF80000, 0, 0x0A); _board.Add(0x60, 0, 0x28); _board.Add(0x3F8, 0x55, 0x29);
            _board.Add(0xFFFFFFF0, 0, 0x04); _board.Add(8, 0, 0x18); _board.Add(0xFFFFFFF1, 0xFF, 0x82);
        };
        var lines = Run("log", "--follow", "--all", "--timeout", "0.3").Output.Split(Environment.NewLine).Select(line => line[14..]);
        Assert.Equal(["FFFFFFF0 read EA", "FFF80000 read not answered", "port 0060 read", "port 03F8 write 55", "aborted cycle",
                      "cycle type 8", "FFFFFFF1 read FF TOO LATE"], lines);
        Assert.Equal(0x15, _board.Mode);
    }

    [Fact]
    public void Follow_CtrlC()
    {
        _board.OnStatus = n => { if (n == 6) _stop.Cancel(); };
        Assert.Equal(0, Run("log", "--follow").Code);
    }

    // ---- wait ----

    [Theory]
    [InlineData("2a")]
    [InlineData("0x2A")]
    public void Wait_ForACode(string code)
    {
        _board.Post(0x2A);                                    // an old one does not count
        _board.OnStatus = n => { if (n == 6) _board.Post(0x10); if (n == 8) _board.Post(0x2A, 0x2B); };
        var json = RunJson(0, "wait", code);
        Assert.True((bool)json["found"]!);
        Assert.Equal("""["10","2A"]""", json["codes"]!.ToJsonString());
    }

    [Fact]
    public void Wait_ForAnyCode()
    {
        _board.OnStatus = n => { if (n == 6) _board.Post(0x10, 0x11); };
        Assert.StartsWith("POST 10 after", Run("wait").Output);
    }

    [Fact]
    public void Wait_ExplainsWhyNothingCame()
    {
        Assert.Equal("No POST code 2A in 0.1 s. No codes came.", Run("wait", "2A", "--timeout", "0.1").Output);
        _board.Post(0x2A);
        Assert.Contains("The last one, before this command, was 2A", Run("wait", "2A", "--timeout", "0.1").Output);
        _board.State1 = 0;
        Assert.Equal("No POST code in 0.1 s. The motherboard is off.", Run("wait", "--timeout", "0.1").Output);
        _board.OnStatus = _ => _board.Post(0x55);
        var json = RunJson(1, "wait", "2A", "--timeout", "0.1");
        Assert.False((bool)json["found"]!);
        Assert.Contains("the last one is 55", (string)json["message"]!);
    }

    [Fact]
    public void Wait_CtrlC()
    {
        _stop.Cancel();
        var result = Run("wait", "2A");
        Assert.Equal((1, "Stopped before POST code 2A came. No codes came."), (result.Code, result.Output));
    }

    // ---- connection ----

    [Fact]
    public void NoAnswer_IsExitCode3()
    {
        _board.Silent = true;
        var result = Run("status");
        Assert.Equal((3, ""), (result.Code, result.Output));
        Assert.Contains("no emulator answers", result.Error);
        Assert.Contains("no emulator answers", (string)RunJson(3, "status")["error"]!);
    }

    [Fact]
    public void TheRestOfAnInterruptedProgramIsSkipped()
    {
        _board.LeaveUnread(0xA5, 1, 2, 3);
        Assert.Equal(0, Run("status").Code);
        _board.LeaveUnfinished((byte)'W', 0, 0, 0, 0x10, 0, 1, 2, 3);
        Assert.Equal(0, Run("status").Code);
        Assert.Equal(0, _board.Image[3]);
    }

    [Theory]
    [InlineData(3, true)]
    [InlineData(4, false)]
    public void ASilentPortIsOpenedAgain(int silent, bool works)
    {
        var boards = new List<FakeBoard>();
        ILink OpenNext()
        {
            Assert.All(boards, board => Assert.True(board.Disposed));
            boards.Add(new FakeBoard { Silent = boards.Count < silent });
            return boards[^1];
        }
        if (works) SerialLink.Open("COM9", OpenNext);
        else Assert.Throws<NoAnswerException>(() => SerialLink.Open("COM9", OpenNext));
        Assert.Equal(4, boards.Count);
        Assert.Equal(!works, boards[^1].Disposed);
    }

    // ---- command line ----

    [Theory]
    [InlineData("fly")]
    [InlineData("load")]
    [InlineData("load", "a", "b")]
    [InlineData("status", "x")]
    [InlineData("status", "--force")]
    [InlineData("status", "--port")]
    [InlineData("status", "--json=1")]
    [InlineData("log", "--all")]
    [InlineData("log", "--timeout", "5")]
    [InlineData("wait", "123")]
    [InlineData("wait", "zz")]
    [InlineData("wait", "--timeout", "soon")]
    [InlineData("wait", "--timeout", "-1")]
    public void BadCommandLine_IsExitCode2(params string[] args)
    {
        var result = Run(args);
        Assert.Equal((2, ""), (result.Code, result.Output));
        Assert.EndsWith("See lpcflashemu --help.", result.Error);
        Assert.Empty(_board.Modes);
    }

    [Fact]
    public void OptionsMayStandAnywhere() => Assert.Equal("COM3", (string)RunJson(0, "--port", "COM3", "status")["port"]!);
}
