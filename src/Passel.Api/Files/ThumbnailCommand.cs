using System.ComponentModel;
using System.Diagnostics;

namespace Passel.Api.Files;

/// <summary>
///     <c>thumbnail &lt;file&gt;</c>: writes one image's thumbnail to the standard output. The API runs it for each image
///     (<see cref="ThumbnailProcess" />), so that one made to crash the decoder, or to use up memory or time, takes only
///     this process down. It builds no host and reads no configuration, and is started without the API's secrets.
/// </summary>
internal static class ThumbnailCommand
{
    public const string Name = "thumbnail";

    /// <summary>The thumbnail is on the standard output, whole.</summary>
    public const int Made = 0;

    /// <summary>The file is no image that can be decoded, or too large a one.</summary>
    public const int NoThumbnail = 3;

    /// <summary>Something is wrong with this program or where it runs, not with the image.</summary>
    public const int Failed = 4;

    public static int Run(string path)
    {
        try
        {
            GiveWay();

            if (ThumbnailImage.Make(path) is not { } thumbnail)
                return NoThumbnail;

            using var output = Console.OpenStandardOutput();
            output.Write(thumbnail);

            return Made;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex);

            return Failed;
        }
    }

    /// <summary>
    ///     The API and the database go first: for the processor, and when the server runs out of memory. A host that
    ///     doesn't allow one of these still gets its thumbnails.
    /// </summary>
    private static void GiveWay()
    {
        try
        {
            using var self = Process.GetCurrentProcess();
            self.PriorityClass = ProcessPriorityClass.BelowNormal;
        }
        catch (Win32Exception)
        {
            // It runs at the API's own priority
        }

        try
        {
            // The first process the kernel ends when there is no memory left. Any process may say so of itself
            if (OperatingSystem.IsLinux())
                File.WriteAllText("/proc/self/oom_score_adj", "1000");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            // The kernel then chooses for itself
        }
    }
}
