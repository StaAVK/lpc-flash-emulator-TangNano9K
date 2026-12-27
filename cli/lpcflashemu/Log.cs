using System.Text.Json.Nodes;

namespace LpcFlashEmu;

/// <summary>
/// One entry of the FPGA log: an LPC cycle, or an event (a flash operation, the end of a reset).
/// Flags: bit 0 write, 1 address in the chip, 2 aborted (Address has no meaning), 3 not answered, 4 another cycle type
/// (Address is the type), 5 I/O cycle (Address is the port), 6 event (bits 2-0: index in FlashOperations, or
/// 6 = reset), 7 the memory was late. Number counts all entries, modulo 65536.
/// </summary>
readonly record struct LogEntry(uint Address, byte Data, byte Flags, int Number)
{
    static readonly string[] FlashOperations =
        ["byte program", "sector erase", "block erase", "chip erase", "software ID entry", "software ID exit"];

    bool Has(int bit) => (Flags & 1 << bit) != 0;

    public bool IsReset => Flags == 0x46;
    public bool IsFlash => Has(6) && !IsReset;
    public bool IsPost => Flags == 0x29 && Address == 0x80;

    /// <summary>What a user normally wants to see: POST codes, resets, flash operations.</summary>
    public bool IsEvent => IsReset || IsFlash || IsPost;

    string FlashOperation => (Flags & 7) < FlashOperations.Length ? FlashOperations[Flags & 7] : $"operation {Flags & 7}";

    string Kind => IsReset ? "reset" : IsFlash ? "flash" : IsPost ? "post" : Has(4) ? "other" : Has(2) ? "aborted"
        : (Has(5) ? "io_" : "") + (Has(0) ? "write" : "read");

    public override string ToString() => Kind switch
    {
        "reset" => "reset",
        "post" => $"POST {Data:X2}",
        "flash" => $"flash {FlashOperation}" + ((Flags & 7) <= 2 ? $" {Address:X8}" : ""),
        "io_write" => $"port {Address:X4} write {Data:X2}",
        "io_read" => $"port {Address:X4} read",
        "other" => $"cycle type {Address:X}",
        "aborted" => "aborted cycle",
        var kind => $"{Address:X8} {kind}" + (Has(3) ? " not answered" : $" {Data:X2}") + (Has(7) ? " TOO LATE" : ""),
    };

    public JsonObject ToJson()
    {
        var json = new JsonObject { ["kind"] = Kind };
        switch (Kind)
        {
            case "reset" or "aborted": break;                 // no address: the cycle ended before it was complete
            case "post": json["code"] = $"{Data:X2}"; break;
            case "flash":
                json["operation"] = FlashOperation;
                json["address"] = $"{Address:X8}";
                break;
            case "other": json["type"] = (int)Address; break;
            case "io_read": json["port"] = $"{Address:X4}"; break;
            case "io_write":
                json["port"] = $"{Address:X4}";
                json["data"] = $"{Data:X2}";
                break;
            default:
                json["address"] = $"{Address:X8}";
                json["answered"] = !Has(3);
                if (!Has(3)) json["data"] = $"{Data:X2}";
                if (Has(7)) json["late"] = true;
                break;
        }
        return json;
    }
}

/// <summary>Reads the entries that appear after its creation.</summary>
sealed class LogReader(Emulator emulator)
{
    int _next = emulator.GetStatus().LogCount;

    /// <summary>New entries, and how many were overwritten before they could be read.</summary>
    public (List<LogEntry> Entries, int Lost) Read()
    {
        int count = emulator.GetStatus().LogCount;
        int fresh = (count - _next) & 0xFFFF;
        int wanted = Math.Min(fresh, Emulator.LogDepth);
        var entries = wanted == 0 ? [] : emulator.ReadLog(count - wanted, wanted);
        _next = count;
        return (entries, fresh - entries.Count);
    }

    /// <summary>Everything that is still in the log, the oldest first.</summary>
    public static List<LogEntry> ReadAll(Emulator emulator)
    {
        int count = emulator.GetStatus().LogCount;
        return emulator.ReadLog(count - Emulator.LogDepth, Emulator.LogDepth);
    }
}
