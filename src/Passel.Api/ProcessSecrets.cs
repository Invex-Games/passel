using System.Runtime.InteropServices;

namespace Passel.Api;

/// <summary>Keeps the secrets of a process of the API's from the other processes that run as the same user.</summary>
internal static class ProcessSecrets
{
    /// <summary><c>PR_SET_DUMPABLE</c>.</summary>
    private const int SetDumpable = 4;

    /// <summary>
    ///     On Linux, closes this process's memory and environment to every other process of its user, for good. Without it
    ///     the one that decodes a hostile image (<see cref="Files.ThumbnailCommand" />) could read them in <c>/proc</c>.
    ///     A process that this one starts isn't affected.
    /// </summary>
    public static void Hide()
    {
        if (OperatingSystem.IsLinux() && Prctl(SetDumpable, 0, 0, 0, 0) != 0)
            throw new InvalidOperationException(
                $"Could not close the process to others: error {Marshal.GetLastPInvokeError()}");
    }

    [DllImport("libc", EntryPoint = "prctl", SetLastError = true)]
    private static extern int Prctl(int option, nuint argument2, nuint argument3, nuint argument4, nuint argument5);
}
