using System.Text.RegularExpressions;

namespace Atom.Helpers;

/// <summary>A signer's certificate digests, as apksigner prints them: lower-case hex without separators.</summary>
internal sealed record ApksignerCertificate(string Label, string Sha1, string Sha256);

/// <summary>
///     Reads the signers from the output of <c>apksigner verify --verbose --print-certs</c>. It has no Atom types, so
///     the build's tests compile it on its own (<c>tests/Passel.Build.Tests</c>).
/// </summary>
/// <remarks>
///     The label before each certificate line depends on the build tools' version: up to 36.x it is
///     <c>Signer #1 certificate SHA-1 digest: …</c>; from 37.0 it names the newest scheme that verified, as in
///     <c>V2 Signer: certificate SHA-1 digest: …</c>, <c>V3.0 Signer: …</c>, or <c>V2 Signer #1: …</c> when there are
///     several signers. Lines end in LF or CRLF.
/// </remarks>
internal static partial class ApksignerOutput
{
    /// <summary>
    ///     The signers in <paramref name="output" />, one per label, in the order printed. Throws
    ///     <see cref="FormatException" /> when a signer has a SHA-1 but no SHA-256, a label repeats a different
    ///     certificate, or the <c>Number of signers</c> line disagrees with the signers found.
    /// </summary>
    public static IReadOnlyList<ApksignerCertificate> Signers(string output)
    {
        var sha1s = new List<(string Label, string Digest)>();
        var sha256s = new Dictionary<string, string>(StringComparer.Ordinal);

        foreach (Match match in CertificateDigest().Matches(output))
        {
            var label = match.Groups["label"].Value;

            if (match.Groups["sha1"] is { Success: true } sha1)
            {
                var digest = sha1.Value.ToLowerInvariant();

                if (sha1s.Any(signer => signer.Label == label))
                    throw new FormatException($"apksigner printed two SHA-1 digests for {label}");

                sha1s.Add((label, digest));
            }
            else if (!sha256s.TryAdd(label, match.Groups["sha256"].Value.ToLowerInvariant()))
                throw new FormatException($"apksigner printed two SHA-256 digests for {label}");
        }

        var signers = sha1s
            .Select(signer => new ApksignerCertificate(signer.Label,
                signer.Digest,
                sha256s.TryGetValue(signer.Label, out var sha256)
                    ? sha256
                    : throw new FormatException($"apksigner printed no certificate SHA-256 digest for {signer.Label}")))
            .ToList();

        if (NumberOfSigners().Match(output) is { Success: true } number &&
            int.Parse(number.Groups["count"].Value) != signers.Count)
            throw new FormatException(
                $"apksigner reported {number.Groups["count"].Value} signers but printed certificates for {signers.Count}");

        return signers;
    }

    // "Signer #1 certificate", "V2 Signer: certificate", "V3.0 Signer: certificate", "V2 Signer #1: certificate".
    // The word "certificate" keeps out the "public key SHA-1 digest" lines beside them
    [GeneratedRegex(
        @"^(?<label>(?:V[0-9]+(?:\.[0-9]+)* )?Signer(?: #[0-9]+)?):? certificate (?:SHA-1 digest: (?<sha1>[0-9a-fA-F]{40})|SHA-256 digest: (?<sha256>[0-9a-fA-F]{64}))\s*$",
        RegexOptions.Multiline | RegexOptions.CultureInvariant)]
    private static partial Regex CertificateDigest();

    [GeneratedRegex(@"^Number of signers: (?<count>[0-9]+)\s*$", RegexOptions.Multiline | RegexOptions.CultureInvariant)]
    private static partial Regex NumberOfSigners();
}
