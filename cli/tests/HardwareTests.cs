namespace LpcFlashEmu.Tests;

/// <summary>Runs only with LPCFLASHEMU_TEST_PORT=COM7 (the port of a board with the top_lpc_selftest design).</summary>
sealed class HardwareFactAttribute : FactAttribute
{
    public static readonly string? Port = Environment.GetEnvironmentVariable("LPCFLASHEMU_TEST_PORT");
    public HardwareFactAttribute() { if (string.IsNullOrEmpty(Port)) Skip = "LPCFLASHEMU_TEST_PORT is not set"; }
}

public class HardwareTests
{
    /// <summary>The motherboard inside the design reads the image, erases and programs a sector and sends 19 POST codes.</summary>
    [HardwareFact]
    public void ASelfTestIsSeenByEveryCommand()
    {
        string file = Path.GetTempFileName();
        try
        {
            var image = new byte[512 * 1024];
            new Random(1).NextBytes(image);
            File.WriteAllBytes(file, image);
            Assert.Equal(0, Run(SerialLink.Connect, "load", file).Code);
            Assert.Contains("\"image_changed\":false", Run(SerialLink.Connect, "status", "--json").Output);

            var wait = Run(port =>
            {
                var emulator = SerialLink.Connect(port);
                emulator.SetMode((Mode)0x95);                 // bit 7 starts the self-test
                return emulator;
            }, "wait", "--timeout", "10");
            Assert.Equal((0, "POST 00"), (wait.Code, wait.Output[..7]));   // the first code: no bad cycles
            Thread.Sleep(100);

            var events = Run(SerialLink.Connect, "log").Output.Split(Environment.NewLine);
            Assert.Equal(["flash sector erase FFFA0000", "flash byte program FFFA0000"], events[^4..^2]);
            Assert.Equal(19, events[^2..].Sum(line => line.Split(' ').Length - 1));
            Assert.Contains("\"image_changed\":true", Run(SerialLink.Connect, "status", "--json").Output);

            Assert.Equal(0, Run(SerialLink.Connect, "save", file, "--force").Code);
            for (int i = 0; i < 4096; i++) image[0x20000 + i] = i < 256 ? (byte)(7 * i + 3) : (byte)0xFF;
            Assert.Equal(image, File.ReadAllBytes(file));
            Assert.Equal(0, Run(SerialLink.Connect, "off").Code);
        }
        finally { File.Delete(file); }
    }

    static (int Code, string Output) Run(Func<string?, Emulator> connect, params string[] args)
    {
        var output = new StringWriter();
        int code = Program.Run([.. args, "--port", HardwareFactAttribute.Port!], connect, output, output, CancellationToken.None);
        return (code, output.ToString().TrimEnd());
    }
}
