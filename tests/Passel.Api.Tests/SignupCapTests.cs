using System.Net;
using System.Net.Http.Json;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Npgsql;
using Passel.Api.Auth;
using Passel.Api.Tests.Infrastructure;
using Passel.Api.Users;

namespace Passel.Api.Tests;

/// <summary>
///     The signup cap (decision 0006): only a new account past the cap is refused, an existing one always signs in,
///     the allow list lets the owner's invitees past it, and concurrent sign-ins can't both take the last place.
/// </summary>
/// <remarks>
///     Each test has a database of its own, since the cap counts every account in it and the shared one collects them
///     from every test. Google is <see cref="FakeGoogle" />.
/// </remarks>
public sealed class SignupCapTests(ApiFixture fixture)
{
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Under_the_cap_each_new_sign_in_creates_an_account()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, cap: 3);
        using var anonymous = api.CreateClient(null);

        for (var i = 0; i < 3; i++)
            Assert.Equal(HttpStatusCode.OK, (await SignIn(anonymous, FakeGoogle.NewSubject())).StatusCode);

        Assert.Equal(3L, await Accounts(database));
    }

    [Fact]
    public async Task At_the_cap_a_new_sign_in_gets_403_full_and_creates_nothing()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var api = Start(database, cap: 1);
        using var anonymous = api.CreateClient(null);

        Assert.Equal(HttpStatusCode.OK, (await SignIn(anonymous, FakeGoogle.NewSubject())).StatusCode);

        using var refused = await SignIn(anonymous, FakeGoogle.NewSubject());

        Assert.Equal(HttpStatusCode.Forbidden, refused.StatusCode);
        Assert.Equal("application/problem+json", refused.Content.Headers.ContentType?.MediaType);
        Assert.True(refused.Headers.CacheControl?.NoStore, "Cache-Control: no-store");
        Fixtures.AssertMatches("problems/full.json", await refused.ReadJson());
        Assert.Equal(AuthEndpoints.FullProblemType, (await refused.ReadJson()).GetProperty("type").GetString());

        Assert.Equal(1L, await Accounts(database));
        Assert.Equal(1L, await Scalar(database, "select count(*) from passel.installation"));
    }

    [Fact]
    public async Task An_existing_user_signs_in_on_a_new_device_past_the_cap()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        var subject = FakeGoogle.NewSubject();

        await using (var api = Start(database, cap: 2))
        {
            using var anonymous = api.CreateClient(null);
            Assert.Equal(HttpStatusCode.OK, (await SignIn(anonymous, subject)).StatusCode);
            Assert.Equal(HttpStatusCode.OK, (await SignIn(anonymous, FakeGoogle.NewSubject())).StatusCode);
        }

        // The owner lowers the cap below the accounts there are: nobody already in is turned away
        await using var lowered = Start(database, cap: 1);
        using var client = lowered.CreateClient(null);

        Assert.Equal(HttpStatusCode.OK, (await SignIn(client, subject, issuer: "accounts.google.com")).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await SignIn(client, FakeGoogle.NewSubject())).StatusCode);

        Assert.Equal(2L, await Accounts(database));
        Assert.Equal(3L, await Scalar(database, "select count(*) from passel.installation"));
    }

    [Fact]
    public async Task The_allow_list_lets_a_listed_subject_or_verified_email_past_the_cap()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        var listed = FakeGoogle.NewSubject();

        await using var api = Start(database, cap: 0, allowList: $" {listed} , Invited@Example.com");
        using var anonymous = api.CreateClient(null);

        // By subject, whatever the email
        Assert.Equal(HttpStatusCode.OK, (await SignIn(anonymous, listed, email: null)).StatusCode);

        // By verified email, ignoring case, as a boolean or as the string Google once wrote
        Assert.Equal(HttpStatusCode.OK,
            (await SignIn(anonymous, FakeGoogle.NewSubject(), email: "invited@example.com", emailVerified: true)).StatusCode);
        Assert.Equal(HttpStatusCode.OK,
            (await SignIn(anonymous, FakeGoogle.NewSubject(), email: "INVITED@example.com", emailVerified: "true")).StatusCode);

        // An email Google hasn't verified isn't enough, nor is an unlisted one, nor a listed one with no flag
        Assert.Equal(HttpStatusCode.Forbidden,
            (await SignIn(anonymous, FakeGoogle.NewSubject(), email: "invited@example.com", emailVerified: false)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden,
            (await SignIn(anonymous, FakeGoogle.NewSubject(), email: "invited@example.com")).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden,
            (await SignIn(anonymous, FakeGoogle.NewSubject(), email: "other@example.com", emailVerified: true)).StatusCode);

        Assert.Equal(3L, await Accounts(database));

        // The email was only checked: it isn't stored
        Assert.Equal(0L, await Scalar(database, "select count(*) from passel.mt_doc_user where data::text ilike '%example.com%'"));
    }

    /// <summary>
    ///     Two APIs on one database, as two processes would be, so the in-process lock can't serialise them: only the
    ///     advisory lock stands between the contenders and an account past the cap. Production, as the API's own
    ///     role, so the role may take the lock.
    /// </summary>
    [Fact]
    public async Task Concurrent_new_sign_ins_in_two_processes_never_pass_the_cap()
    {
        const int cap = 5;
        const int contenders = 24;

        await using var database = await SchemaDatabase.Create(fixture);
        Assert.Equal(0, (await SchemaDatabase.RunMigrate(database.Owner)).ExitCode);

        var settings = new Dictionary<string, string> { ["Signup:Cap"] = cap.ToString() };
        await using var first = new ApiFactory(database.Api, "Production", settings: settings);
        await using var second = new ApiFactory(database.Api, "Production", settings: settings);
        first.StartServer();
        second.StartServer();

        // Production can't reach the fake Google over http, so the contenders come in where a sign-in would
        var accounts = new[] { first, second }.Select(a => a.Services.GetRequiredService<UserAccounts>()).ToArray();
        var go = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var signIns = Enumerable.Range(0, contenders).Select(i => Task.Run(async () =>
        {
            await go.Task;

            return await accounts[i % 2].FindOrCreateSignedInUser(
                new(FakeGoogle.Issuer, FakeGoogle.NewSubject(), $"Contender {i}"), Ct);
        }, Ct)).ToArray();

        go.SetResult();
        var users = await Task.WhenAll(signIns);

        Assert.Equal(cap, users.Count(u => u is not null));
        Assert.Equal((long)cap, await Accounts(database));
    }

    [Fact]
    public async Task The_same_new_user_signing_in_twice_at_once_at_the_last_place_gets_one_account()
    {
        await using var database = await SchemaDatabase.Create(fixture);
        await using var first = Start(database, cap: 1);
        await using var second = Start(database, cap: 1);

        var identity = new GoogleIdentity(FakeGoogle.Issuer, FakeGoogle.NewSubject(), "Twice");
        var accounts = new[] { first, second }.Select(a => a.Services.GetRequiredService<UserAccounts>()).ToArray();

        var users = await Task.WhenAll(accounts.Select(a => a.FindOrCreateSignedInUser(identity, Ct)));

        Assert.All(users, Assert.NotNull);
        Assert.Equal(users[0]!.Id, users[1]!.Id);
        Assert.Equal(1L, await Accounts(database));
    }

    [Theory]
    [InlineData(null, 100)]
    [InlineData("0", 0)]
    [InlineData("250", 250)]
    public void The_cap_defaults_to_100(string? cap, int expected)
    {
        var configuration = Configuration(cap is null ? [] : [("Signup:Cap", cap)]);

        Assert.Equal(expected, SignupOptions.Read(configuration).Cap);
    }

    [Theory]
    [InlineData("-1")]
    [InlineData("lots")]
    public void A_cap_that_is_not_a_whole_number_is_refused(string cap) =>
        Assert.Throws<InvalidOperationException>(() => SignupOptions.Read(Configuration([("Signup:Cap", cap)])));

    [Fact]
    public void The_allow_list_reads_a_comma_separated_string_or_a_list()
    {
        Assert.Equal(["123", "a@example.com"],
            SignupOptions.Read(Configuration([("Signup:AllowList", " 123, a@example.com ,,")])).AllowList);

        Assert.Equal(["123", "456"],
            SignupOptions.Read(Configuration([("Signup:AllowList:0", "123"), ("Signup:AllowList:1", "456")])).AllowList);

        Assert.Empty(SignupOptions.Read(Configuration([("Signup:AllowList", "")])).AllowList);
    }

    private static IConfiguration Configuration((string Key, string Value)[] values) =>
        new ConfigurationBuilder()
            .AddInMemoryCollection(values.Select(v => new KeyValuePair<string, string?>(v.Key, v.Value)))
            .Build();

    private static ApiFactory Start(SchemaDatabase database, int cap, string? allowList = null)
    {
        var settings = new Dictionary<string, string> { ["Signup:Cap"] = cap.ToString() };

        if (allowList is not null)
            settings["Signup:AllowList"] = allowList;

        var api = new ApiFactory(database.Admin, "Development", settings: settings);
        api.StartServer();

        return api;
    }

    private static Task<HttpResponseMessage> SignIn(HttpClient client, string subject,
        string issuer = FakeGoogle.Issuer, string? email = "someone@example.com", object? emailVerified = null)
    {
        var nonce = Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(16));
        var idToken = FakeGoogle.IdToken(subject, nonce, issuer: issuer, email: email, emailVerified: emailVerified);

        return client.PostAsJsonAsync("/api/auth/google", new { idToken, nonce }, Ct);
    }

    private static async Task<long> Accounts(SchemaDatabase database) =>
        await Scalar(database, "select count(*) from passel.mt_doc_user where issuer is not null");

    private static async Task<long> Scalar(SchemaDatabase database, string sql)
    {
        await using var connection = new NpgsqlConnection(database.Admin);
        await connection.OpenAsync(Ct);
        await using var command = new NpgsqlCommand(sql, connection);

        return Convert.ToInt64(await command.ExecuteScalarAsync(Ct));
    }
}
