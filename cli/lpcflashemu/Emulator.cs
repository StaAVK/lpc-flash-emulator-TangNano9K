namespace LpcFlashEmu;

/// <summary>The bits of the FPGA's mode register that this program uses. After power-on all of them are 0.</summary>
[Flags]
enum Mode : byte
{
    None = 0,
    /// <summary>Answer the motherboard; otherwise only listen.</summary>
    Reply = 0x01,
    /// <summary>Log all I/O cycles, not only POST codes.</summary>
    AllIo = 0x02,
    /// <summary>Do not log memory cycles.</summary>
    NoMemory = 0x04,
    /// <summary>No effect in the FPGA. Set after a load, lost with the power, like the image itself.</summary>
    ImageLoaded = 0x10,
}

sealed record Status(Mode Mode, int LogCount, bool BoardOn, bool BoardInReset, int MaxWaits, int LateReads);

/// <summary>
/// The PC side of the command interface: sends a command and waits for its answer, whose size is known in advance.
/// Every failure is a <see cref="LinkException"/>.
/// </summary>
sealed class Emulator : IDisposable
{
    public const int ImageSize = 512 * 1024;
    public const int LogDepth = 512;
    const int Block = 0x8000;
    const byte Ack = 0x06, Pong = 0xA5;

    readonly ILink _link;

    public string Port { get; }

    public Emulator(ILink link, string port)
    {
        _link = link;
        Port = port;
        Synchronize();
    }

    public void Dispose() => _link.Dispose();

    /// <summary>
    /// A program that was stopped in the middle of a command leaves the FPGA waiting for the rest of it (52 ms) or
    /// still sending the answer. PING must bring exactly one byte.
    /// </summary>
    void Synchronize()
    {
        var answer = new byte[2];
        for (int attempt = 0; attempt < 2; attempt++)
        {
            _link.DiscardReceived();
            _link.Send([(byte)'P']);
            if (_link.Receive(answer, 100) == 1 && answer[0] == Pong) return;
            var rest = new byte[4096];
            // Until 100 ms of silence, or 400 KB: the longest answer has 64 KB
            for (int i = 0; i < 100 && _link.Receive(rest, 100) > 0; i++) { }
        }
        throw new NoAnswerException($"{Port} is there, but no emulator answers. Is the emulator design loaded into the FPGA?");
    }

    byte[] Ask(byte[] command, int answerSize)
    {
        _link.Send(command);
        var answer = new byte[answerSize];
        int have = _link.Receive(answer, 1000 + answerSize / 100);
        if (have != answerSize)
            throw new LinkException($"The emulator on {Port} has stopped answering ({have} of {answerSize} bytes). " +
                                    "Try again; if it does not help, reconnect the board.");
        return answer;
    }

    void Expect(byte[] command, byte wanted)
    {
        byte answer = Ask(command, 1)[0];
        if (answer != wanted) throw new LinkException($"Unexpected answer from {Port}: {answer:X2} instead of {wanted:X2}. Try again.");
    }

    static byte[] Header(char command, int address, int length) =>
        [(byte)command, (byte)(address >> 16), (byte)(address >> 8), (byte)address, (byte)(length >> 8), (byte)length];

    public void WriteImage(byte[] image)
    {
        for (int at = 0; at < image.Length; at += Block)
        {
            int size = Math.Min(Block, image.Length - at);
            Expect([.. Header('W', at, size), .. image.AsSpan(at, size)], Ack);
        }
    }

    public byte[] ReadImage()
    {
        var image = new byte[ImageSize];
        for (int at = 0; at < ImageSize; at += Block) Ask(Header('R', at, Block), Block).CopyTo(image, at);
        return image;
    }

    public Status GetStatus()
    {
        byte[] a = Ask([(byte)'G'], 6);
        return new Status((Mode)a[0], a[1] << 8 | a[2], (a[3] & 0x80) != 0, (a[3] & 0x40) == 0, a[4], a[5]);
    }

    public void SetMode(Mode mode) => Expect([(byte)'M', (byte)mode], Ack);

    /// <summary>The motherboard has programmed or erased the flash since the last write of the PC.</summary>
    public bool ImageChanged() => (Ask([(byte)'F'], 4)[3] & 2) != 0;

    /// <summary>
    /// Log entries from number <paramref name="first"/> on (modulo 65536). Entries that are not in the ring, because they
    /// have been overwritten or have never existed, are left out.
    /// </summary>
    public List<LogEntry> ReadLog(int first, int count)
    {
        var entries = new List<LogEntry>(count);
        while (count > 0)
        {
            int part = Math.Min(count, 64);                   // many requests at once: every separate one costs a USB round trip
            var request = new byte[3 * part];
            for (int i = 0; i < part; i++)
            {
                int slot = (first + i) & (LogDepth - 1);
                (request[3 * i], request[3 * i + 1], request[3 * i + 2]) = ((byte)'L', (byte)(slot >> 8), (byte)slot);
            }
            byte[] answer = Ask(request, 8 * part);
            for (int i = 0; i < part; i++)
            {
                var a = answer.AsSpan(8 * i, 8);
                var entry = new LogEntry((uint)(a[0] << 24 | a[1] << 16 | a[2] << 8 | a[3]), a[4], a[5], a[6] << 8 | a[7]);
                if (entry.Number == ((first + i) & 0xFFFF)) entries.Add(entry);
            }
            first += part;
            count -= part;
        }
        return entries;
    }
}
