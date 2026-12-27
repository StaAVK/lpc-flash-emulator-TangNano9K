using System.Diagnostics;
using System.IO.Ports;
using Microsoft.Win32;

namespace LpcFlashEmu;

/// <summary>There is no working connection to the board. The message tells the user what to do.</summary>
class LinkException(string message) : Exception(message);

/// <summary>The port works, but there is no emulator behind it.</summary>
sealed class NoAnswerException(string message) : LinkException(message);

/// <summary>A byte channel to the FPGA: the serial port, or a model of the board in the tests.</summary>
interface ILink : IDisposable
{
    void Send(byte[] data);

    /// <summary>Waits until the buffer is full. Returns the number of bytes received: fewer after the time-out.</summary>
    int Receive(byte[] buffer, int timeoutMs);

    void DiscardReceived();
}

/// <summary>The USB serial port of the Tang Nano 9K.</summary>
sealed class SerialLink : ILink
{
    const int Baud = 3_000_000;
    readonly SerialPort _port;

    SerialLink(string name)
    {
        // The buffers are larger than any answer: Windows must never drop a byte
        _port = new SerialPort(name, Baud) { ReadBufferSize = 1 << 20, WriteBufferSize = 1 << 17, WriteTimeout = 3000 };
        _port.Open();
    }

    public void Send(byte[] data) => Guard(() => { _port.Write(data, 0, data.Length); return 0; });

    public int Receive(byte[] buffer, int timeoutMs) => Guard(() =>
    {
        var clock = Stopwatch.StartNew();
        int have = 0;
        while (have < buffer.Length)
        {
            int left = timeoutMs - (int)clock.ElapsedMilliseconds;
            if (left <= 0) break;
            _port.ReadTimeout = left;
            try { have += _port.Read(buffer, have, buffer.Length - have); }
            catch (TimeoutException) { break; }
        }
        return have;
    });

    public void DiscardReceived() => Guard(() => { _port.DiscardInBuffer(); return 0; });

    public void Dispose()
    {
        try { _port.Dispose(); }
        catch (IOException) { }                               // the cable has been unplugged
    }

    T Guard<T>(Func<T> action)
    {
        try { return action(); }
        catch (Exception e) when (e is IOException or InvalidOperationException or UnauthorizedAccessException or TimeoutException)
        {
            throw new LinkException($"The connection on {_port.PortName} is broken ({e.Message.TrimEnd('.')}). Check the USB cable.");
        }
    }

    /// <summary>Opens the given port, or finds the board when <paramref name="port"/> is null.</summary>
    public static Emulator Connect(string? port)
    {
        if (port != null) return Open(port);

        var candidates = FindBoards();
        if (candidates.Count == 0)
            throw new LinkException(OperatingSystem.IsWindows()
                ? "No Tang Nano 9K found. Connect it with a USB cable, or give its port, for example --port COM7."
                : "Give the serial port of the Tang Nano 9K, for example --port /dev/ttyUSB1.");

        var found = new List<Emulator>();
        var problems = new List<string>();
        foreach (string name in candidates)
        {
            try { found.Add(Open(name)); }
            catch (LinkException e) { problems.Add(e.Message); }
        }
        if (found.Count == 1) return found[0];
        foreach (var emulator in found) emulator.Dispose();
        throw new LinkException(found.Count == 0
            ? string.Join(Environment.NewLine, problems)
            : $"Several emulators are connected. Choose one: --port {string.Join(" or --port ", found.Select(e => e.Port))}.");
    }

    static Emulator Open(string name) => Open(name, () =>
    {
        for (int attempt = 1; ; attempt++)
        {
            try { return new SerialLink(name); }
            catch (UnauthorizedAccessException)
            {
                // Windows needs a moment to release the port of a program that has been killed
                if (attempt == 10)
                    throw new LinkException($"{name} is in use by another program. Close it (another lpcflashemu, a terminal) and try again.");
                Thread.Sleep(50);
            }
            catch (Exception e) when (e is IOException or ArgumentException)
            {
                throw new LinkException($"Cannot open {name}: {e.Message}");
            }
        }
    });

    /// <summary>
    /// When a program is killed while it sends data, the USB side of the board stops passing data on. Only closing the
    /// port and opening it again helps, so a silent board gets several chances.
    /// </summary>
    internal static Emulator Open(string name, Func<ILink> open)
    {
        for (int attempt = 1; ; attempt++)
        {
            var link = open();
            try { return new Emulator(link, name); }
            catch (Exception e)
            {
                link.Dispose();
                if (e is not NoAnswerException || attempt == 4) throw;
            }
        }
    }

    /// <summary>
    /// COM ports of the USB chip of the board. It presents itself as an FTDI FT2232 (0403:6010), and so do other
    /// boards; Emulator checks that an emulator answers.
    /// </summary>
    static List<string> FindBoards()
    {
        var result = new List<string>();
        if (!OperatingSystem.IsWindows()) return result;
        string[] present = SerialPort.GetPortNames();         // the registry also remembers unplugged boards
        using var bus = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Enum\FTDIBUS");
        foreach (string device in bus?.GetSubKeyNames() ?? [])
        {
            if (!device.StartsWith("VID_0403+PID_6010", StringComparison.OrdinalIgnoreCase)) continue;
            using var key = bus!.OpenSubKey(device + @"\0000\Device Parameters");
            if (key?.GetValue("PortName") is string name && present.Contains(name) && !result.Contains(name))
                result.Add(name);
        }
        return result;
    }
}
