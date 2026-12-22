using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using Microsoft.Extensions.Options;

namespace Passel.Api.Files;

/// <summary>
///     Has a thumbnail made in a process of its own (<see cref="ThumbnailCommand" />), and ends it when it takes too long
///     or too much memory. A native decoder can't be stopped any other way, and a crash in it would be the API's.
/// </summary>
/// <remarks>It isn't a sandbox: the process runs as the API's user, and can read the files that the API can.</remarks>
public sealed partial class ThumbnailProcess(IOptions<ThumbnailOptions> options, ILogger<ThumbnailProcess> logger)
{
    /// <summary>More than a thumbnail's 4 MB of pixels can come to in WebP, by far.</summary>
    private const int MaxOutputBytes = 2 * 1024 * 1024;

    /// <summary>How often the process's memory is looked at.</summary>
    private static readonly TimeSpan LookEvery = TimeSpan.FromMilliseconds(10);

    private readonly ThumbnailOptions _options = options.Value;

    /// <summary>
    ///     The thumbnail of the image in a file, or null when there can't be one: it is no image, it is damaged, or it
    ///     crashed the process or broke its limits.
    /// </summary>
    /// <param name="fileId">For the log.</param>
    /// <exception cref="InvalidOperationException">The process itself doesn't work, whatever the image.</exception>
    /// <exception cref="OperationCanceledException">The process was ended, and says nothing of the image.</exception>
    public async Task<byte[]?> Make(Guid fileId, string path, CancellationToken cancellationToken)
    {
        using var process = Start(path);

        try
        {
            // Both are read while it runs: it would wait forever to write into a full pipe
            var output = new byte[MaxOutputBytes];
            var reading = process.StandardOutput.BaseStream.ReadAtLeastAsync(output, output.Length,
                throwOnEndOfStream: false, CancellationToken.None).AsTask();
            var errors = process.StandardError.ReadToEndAsync(CancellationToken.None);

            if (await Watch(process, cancellationToken) is { } broken)
            {
                LogStopped(fileId, broken);

                return null;
            }

            switch (process.ExitCode)
            {
                case ThumbnailCommand.Made:
                    return output[..await reading];

                case ThumbnailCommand.NoThumbnail:
                    return null;

                case var code when IsCrash(code):
                    LogCrashed(fileId, code);

                    return null;

                case var code:
                    throw new InvalidOperationException(
                        $"The thumbnail process ended with {code.ToString(CultureInfo.InvariantCulture)}: {await errors}");
            }
        }
        finally
        {
            await End(process);
        }
    }

    /// <summary>Waits for the process to end, or answers with the limit it broke.</summary>
    private async Task<string?> Watch(Process process, CancellationToken cancellationToken)
    {
        var started = Stopwatch.GetTimestamp();
        var ended = process.WaitForExitAsync(cancellationToken);

        while (await Task.WhenAny(ended, Task.Delay(LookEvery, cancellationToken)) != ended)
        {
            cancellationToken.ThrowIfCancellationRequested();

            if (Stopwatch.GetElapsedTime(started) > _options.Timeout)
                return "time";

            if (Memory(process) > _options.MaxMemoryBytes)
                return "memory";
        }

        await ended;

        return null;
    }

    private static Process Start(string path)
    {
        // The runtime this process runs on, whether it was started as "dotnet Passel.Api.dll" or not
        var dotnet = Path.GetFullPath(Path.Combine(RuntimeEnvironment.GetRuntimeDirectory(), "..", "..", "..",
            OperatingSystem.IsWindows() ? "dotnet.exe" : "dotnet"));

        var start = new ProcessStartInfo(dotnet, [typeof(ThumbnailProcess).Assembly.Location, ThumbnailCommand.Name, path])
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };

        // Not the API's environment, which holds its secrets. It can't look them up either (ProcessSecrets)
        start.Environment.Clear();

        // Windows, which only ever runs development, needs to know where it is itself
        if (Environment.GetEnvironmentVariable("SystemRoot") is { } systemRoot)
            start.Environment["SystemRoot"] = systemRoot;

        // A quick start for a short run, and no files in /tmp for a debugger
        start.Environment["DOTNET_gcServer"] = "0";
        start.Environment["DOTNET_gcConcurrent"] = "0";
        start.Environment["DOTNET_TieredPGO"] = "0";
        start.Environment["DOTNET_EnableDiagnostics"] = "0";
        start.Environment["DOTNET_SYSTEM_GLOBALIZATION_INVARIANT"] = "1";

        return Process.Start(start) ?? throw new InvalidOperationException("The thumbnail process didn't start");
    }

    /// <summary>The memory only the process has, without the file it maps, or 0 when it has just ended.</summary>
    private static long Memory(Process process)
    {
        try
        {
            if (!OperatingSystem.IsLinux())
            {
                process.Refresh();

                return process.PrivateMemorySize64;
            }

            // In pages: all of it, what is resident, and what of that belongs to files
            var pages = File.ReadAllText($"/proc/{process.Id.ToString(CultureInfo.InvariantCulture)}/statm").Split(' ');

            return (Pages(pages[1]) - Pages(pages[2])) * Environment.SystemPageSize;
        }
        catch (Exception ex) when (ex is IOException or InvalidOperationException or IndexOutOfRangeException or Win32Exception)
        {
            return 0;
        }

        static long Pages(string count) => long.Parse(count, NumberStyles.None, CultureInfo.InvariantCulture);
    }

    /// <summary>Whether the process was ended by a signal such as SIGSEGV or SIGABRT, or on Windows by an exception's code.</summary>
    internal static bool IsCrash(int exitCode) => exitCode is < 0 or (>= 128 + 4 and <= 128 + 11);

    /// <summary>
    ///     Ends the process if it still runs, and waits until it is gone: a killed one keeps its memory for a moment, and
    ///     until then it is still one of the few that may run at once.
    /// </summary>
    private static async Task End(Process process)
    {
        try
        {
            process.Kill();
        }
        catch (Exception ex) when (ex is InvalidOperationException or Win32Exception)
        {
            // It has ended by itself, as it nearly always has
        }

        await process.WaitForExitAsync(CancellationToken.None);
    }

    [LoggerMessage(LogLevel.Warning, "Stopped making the thumbnail of file {FileId}: it took too much {Limit}")]
    private partial void LogStopped(Guid fileId, string limit);

    [LoggerMessage(LogLevel.Warning, "Making the thumbnail of file {FileId} crashed its process, with exit code {ExitCode}")]
    private partial void LogCrashed(Guid fileId, int exitCode);
}
