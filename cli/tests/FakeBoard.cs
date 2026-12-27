namespace LpcFlashEmu.Tests;

/// <summary>
/// A test model of the FPGA's command interface, with the image, the mode register and the log behind it.
/// A read never waits: what is missing "timed out".
/// </summary>
sealed class FakeBoard : ILink
{
    readonly List<byte> _in = [];
    readonly Queue<byte> _out = new();
    readonly byte[][] _log = Enumerable.Range(0, 512).Select(_ => new byte[8]).ToArray();

    public byte[] Image { get; } = new byte[512 * 1024];
    public byte Mode { get; set; }
    public int LogCount { get; set; }
    public byte State1 { get; set; } = 0xC0;                  // the motherboard is on, not in reset
    public byte MaxWaits { get; set; } = 5;
    public byte LateReads { get; set; }
    public bool Changed { get; set; }

    /// <summary>The design in the FPGA is another one, or there is none.</summary>
    public bool Silent { get; set; }
    /// <summary>One bit of the memory is always stored wrong.</summary>
    public bool BadMemory { get; set; }
    /// <summary>Called at every status command with its number: the motherboard does something.</summary>
    public Action<int>? OnStatus { get; set; }
    int _statusCount;

    public List<byte> Modes { get; } = [];
    public bool Disposed { get; private set; }

    public void Add(uint address, byte data, byte flags)
    {
        int n = LogCount;
        _log[n & 511] = [(byte)(address >> 24), (byte)(address >> 16), (byte)(address >> 8), (byte)address, data, flags, (byte)(n >> 8), (byte)n];
        LogCount = (n + 1) & 0xFFFF;
    }

    public void Post(params byte[] codes) { foreach (byte code in codes) Add(0x80, code, 0x29); }
    public void Reset() => Add(0, 0, 0x46);

    /// <summary>What an interrupted program has left behind.</summary>
    public void LeaveUnread(params byte[] bytes) { foreach (byte b in bytes) _out.Enqueue(b); }
    public void LeaveUnfinished(params byte[] command) => _in.AddRange(command);

    public void DiscardReceived() => _out.Clear();
    public void Dispose() => Disposed = true;

    public int Receive(byte[] buffer, int timeoutMs)
    {
        int n = 0;
        while (n < buffer.Length && _out.TryDequeue(out byte b)) buffer[n++] = b;
        if (n < buffer.Length && timeoutMs > 52) _in.Clear();  // the FPGA has dropped an unfinished command
        return n;
    }

    public void Send(byte[] data)
    {
        if (Silent) return;
        _in.AddRange(data);
        while (_in.Count > 0 && Execute() is > 0 and var used) _in.RemoveRange(0, used);
    }

    void Answer(params byte[] bytes) { foreach (byte b in bytes) _out.Enqueue(b); }

    /// <summary>Executes the first command. Returns its length, or 0 if it has not arrived completely.</summary>
    int Execute()
    {
        int size = (char)_in[0] switch { 'W' or 'R' => 6, 'M' => 2, 'L' => 3, _ => 1 };
        if (_in.Count < size) return 0;
        int address = size == 6 ? _in[1] << 16 | _in[2] << 8 | _in[3] : 0, length = size == 6 ? _in[4] << 8 | _in[5] : 0;
        switch ((char)_in[0])
        {
            case 'P': Answer(0xA5); break;
            case 'W' when length > 0:
                if (_in.Count < 6 + length) return 0;
                for (int i = 0; i < length; i++) Image[(address + i) & 0x7FFFF] = _in[6 + i];
                if (BadMemory && address <= 0x12345 && 0x12345 < address + length) Image[0x12345] ^= 0x10;
                Changed = false;
                Answer(0x06);
                return 6 + length;
            case 'R' when length > 0:
                for (int i = 0; i < length; i++) Answer(Image[(address + i) & 0x7FFFF]);
                break;
            case 'M': Mode = _in[1]; Modes.Add(Mode); Answer(0x06); break;
            case 'G':
                OnStatus?.Invoke(_statusCount++);
                Answer(Mode, (byte)(LogCount >> 8), (byte)LogCount, State1, MaxWaits, LateReads);
                break;
            case 'F': Answer(0x46, 0, 0, (byte)(Changed ? 2 : 0)); break;
            case 'L': Answer(_log[(_in[1] << 8 | _in[2]) & 511]); break;
            default: Answer(0x15); break;
        }
        return size;
    }
}
