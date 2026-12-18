using Atom.Helpers;

namespace Passel.Build.Tests;

/// <summary>
///     <see cref="ApksignerOutput" /> against what apksigner printed. Build tools 37.0 changed the labels, which broke
///     the first PublishApk on main; both forms must keep working, since a machine may have either.
/// </summary>
public class ApksignerOutputTests
{
    private const string ThrowawaySha1 = "25afead1c874ef7a4f5893f1f02069c76282c684";
    private const string ThrowawaySha256 = "0a32d1491fd735c03af233fc196386850004dc4a5e9f7b5a2865488576473650";
    private const string Throwaway2Sha1 = "3ac68e74bdb02e7f8bf69566529d84cb4cffa4fc";
    private const string Throwaway2Sha256 = "659547b85a432533f3fdde4afb9981b2fb03cf0d9a25e4cb6f46bc3b12e47496";
    private const string Throwaway3Sha1 = "5bdbf67e54e2ca476855e48c8a1ec7498d68de13";
    private const string Throwaway3Sha256 = "876cd1a2764793a0986e5fdc2e603d265a25ed777c5f24876f07ac10bfd30278";

    public static TheoryData<string, string, string, string> OneSigner => new()
    {
        // The release build signs with v2 only
        { "36.1.0-v2.txt", "Signer #1", ThrowawaySha1, ThrowawaySha256 },
        { "37.0.0-v2.txt", "V2 Signer", ThrowawaySha1, ThrowawaySha256 },
        { "36.1.0-v1-v2-v3.txt", "Signer #1", Throwaway2Sha1, Throwaway2Sha256 },
        { "37.0.0-v1-v2-v3.txt", "V3.0 Signer", Throwaway2Sha1, Throwaway2Sha256 },
    };

    [Theory]
    [MemberData(nameof(OneSigner))]
    public void Reads_the_one_signer(string sample, string label, string sha1, string sha256)
    {
        foreach (var output in new[] { Lf(sample), Crlf(sample) })
        {
            var signer = Assert.Single(ApksignerOutput.Signers(output));

            Assert.Equal(new(label, sha1, sha256), signer);
        }
    }

    [Theory]
    [InlineData("36.1.0-two-signers.txt", "Signer #1", "Signer #2")]
    [InlineData("37.0.0-two-signers.txt", "V2 Signer #1", "V2 Signer #2")]
    public void Reads_every_signer(string sample, string first, string second)
    {
        foreach (var output in new[] { Lf(sample), Crlf(sample) })
            Assert.Equal(
                [new(first, Throwaway2Sha1, Throwaway2Sha256), new(second, Throwaway3Sha1, Throwaway3Sha256)],
                ApksignerOutput.Signers(output));
    }

    [Theory]
    [InlineData("")]
    [InlineData("Verifies\nVerified using v2 scheme (APK Signature Scheme v2): true\n")]
    public void Finds_no_signer_in_output_without_certificates(string output) =>
        Assert.Empty(ApksignerOutput.Signers(output));

    [Fact]
    public void Ignores_the_public_key_digests()
    {
        var output = string.Join('\n',
            Lf("37.0.0-v2.txt").Split('\n').Where(line => !line.Contains("certificate SHA-", StringComparison.Ordinal)));

        Assert.Contains("public key SHA-1 digest", output, StringComparison.Ordinal);
        Assert.Throws<FormatException>(() => ApksignerOutput.Signers(output));
    }

    [Fact]
    public void Rejects_a_signer_without_a_SHA_256()
    {
        var output = string.Join('\n',
            Lf("37.0.0-v2.txt").Split('\n').Where(line => !line.Contains("certificate SHA-256", StringComparison.Ordinal)));

        Assert.Throws<FormatException>(() => ApksignerOutput.Signers(output));
    }

    [Fact]
    public void Rejects_a_count_that_disagrees_with_the_certificates()
    {
        var output = Lf("37.0.0-two-signers.txt").Replace("Number of signers: 2", "Number of signers: 1", StringComparison.Ordinal);

        Assert.Throws<FormatException>(() => ApksignerOutput.Signers(output));
    }

    [Fact]
    public void Reads_upper_case_digests_as_lower_case()
    {
        var output = Lf("37.0.0-v2.txt").Replace(ThrowawaySha1, ThrowawaySha1.ToUpperInvariant(), StringComparison.Ordinal);

        Assert.Equal(ThrowawaySha1, Assert.Single(ApksignerOutput.Signers(output)).Sha1);
    }

    private static string Lf(string sample) =>
        File.ReadAllText(Path.Join(AppContext.BaseDirectory, "apksigner", sample)).ReplaceLineEndings("\n");

    private static string Crlf(string sample) => Lf(sample).Replace("\n", "\r\n", StringComparison.Ordinal);
}
