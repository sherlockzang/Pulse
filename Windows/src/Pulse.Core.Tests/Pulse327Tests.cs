using Pulse.Core.Aggregation;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Core.Pricing;
using Pulse.Core.Storage;
using Xunit;

namespace Pulse.Core.Tests;

/// <summary>Parity with macOS 3.2.3 to 3.2.7: quota summary, project names and the advice about a cheaper model.</summary>
public sealed class Pulse327Tests
{
    private const string Harness = @"C:\Users\me\AppData\Roaming\deepseek-harness\default-workspace";
    private static readonly DateTimeOffset Now = new(2026, 12, 20, 12, 0, 0, TimeSpan.Zero);

    private static async Task WithStoreAsync(IEnumerable<UsageEvent> events, Func<PulseSqliteStore, Task> body)
    {
        var dir = Path.Combine(Path.GetTempPath(), $"pulse-327-tests-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            using var store = new PulseSqliteStore(Path.Combine(dir, "pulse.sqlite"));
            await store.UpsertUsageEventsAsync(events.ToList());
            await body(store);
        }
        finally { Directory.Delete(dir, true); }
    }

    private static UsageEvent Event(string id, ProviderId provider, string session, string? path, string model, long tokens, int minutesAgo) =>
        new(id, provider, "h", "test", session, null, path, model, Now.AddMinutes(-minutesAgo), "2026-12-20",
            PulseDateHelpers.ToLocalHour(Now.AddMinutes(-minutesAgo)), tokens, 0, 0, 0, 0, tokens);

    // -------------------------------------------------------------------------
    // Quota summary in the sidebar
    // -------------------------------------------------------------------------

    private static ProviderQuotaState State(ProviderId provider, params (string Pool, string Window, double? Left)[] windows) =>
        new(provider, new ProviderHealthRecord(provider, ProviderHealthStatus.Normal, "test"),
            windows.Select(w => new QuotaWindowSnapshot(
                provider, "a", w.Pool, w.Pool, w.Window, w.Window, null, w.Left, null, null, null, 5, null, null, null, "test", Now)).ToList());

    private static void AssertLeft(double? session, double? weekly, ProviderQuotaState state, string pool = "gemini")
    {
        var summary = state.SummaryWindows(pool);
        Assert.NotNull(summary);
        Assert.Equal(session, summary.Session?.EffectiveRemainingPercent);
        Assert.Equal(weekly, summary.Weekly?.EffectiveRemainingPercent);
    }

    private static void AssertNoSummary(ProviderQuotaState state, string pool = "gemini") => Assert.Null(state.SummaryWindows(pool));

    [Fact]
    public void QuotaSummary_CoversEveryToolWithAPercentage()
    {
        AssertLeft(73, 86, State(ProviderId.Claude, ("claude", "session", 73), ("claude", "weekly", 86)));
        AssertLeft(40, null, State(ProviderId.CommandCode, ("commandcode", "session", 40), ("commandcode", "credits", null)));
        AssertLeft(null, 12, State(ProviderId.TokenHarbor, ("tokenharbor", "weekly", 12)));
    }

    [Fact]
    public void QuotaSummary_NeverUsesTheLimitOfASingleModel()
    {
        AssertLeft(73, null, State(ProviderId.Claude, ("sonnet", "weekly", 5), ("claude", "session", 73)));
        AssertNoSummary(State(ProviderId.Claude, ("sonnet", "weekly", 5)));
        AssertNoSummary(State(ProviderId.Codex, ("spark", "session", 100), ("spark", "weekly", 100)));
    }

    [Fact]
    public void QuotaSummary_UsesTheChosenAntigravityPool()
    {
        var both = State(ProviderId.Antigravity, ("gemini", "session", 3), ("gemini", "weekly", 28), ("3p", "session", 60), ("3p", "weekly", 70));
        AssertLeft(3, 28, both);
        AssertLeft(60, 70, both, "3p");
        AssertNoSummary(both, "argon");
    }

    [Fact]
    public void QuotaSummary_LeavesOutDailyBudgetsBalancesAndUnknownPercentages()
    {
        AssertLeft(null, 50, State(ProviderId.CustomCredits, ("gateway", "session", 80), ("gateway", "weekly", 50)));
        AssertNoSummary(State(ProviderId.CustomCredits, ("gateway", "session", 80)));
        AssertNoSummary(State(ProviderId.Codex, ("codex", "session", null), ("codex", "weekly", null)));
        AssertNoSummary(State(ProviderId.Claude));
    }

    // -------------------------------------------------------------------------
    // Project names
    // -------------------------------------------------------------------------

    [Theory]
    [InlineData(@"C:\Users\me\Documents\Codex\2026-12-20\macstat-ui\work\app", "macstat-ui")]
    [InlineData(@"C:\Users\me\myproject\src", "myproject")]
    [InlineData(@"C:\Users\me\source\repos\Pulse\src\", "Pulse")]
    [InlineData(@"D:\Pulse\app", "Pulse")]
    [InlineData("/home/me/myproject/src", "myproject")]
    [InlineData(@"\\wsl$\Ubuntu\home\me\myproject\src", "myproject")]
    [InlineData("/mnt/c/Users/me/myproject/src", "myproject")]
    [InlineData(@"C:\Users\me\Documents\pulse-polish\Pulse", "Pulse")]
    // No parent says more, so the folder keeps its own name.
    [InlineData(@"C:\Users\me\app", "app")]
    [InlineData(@"C:\Users\me\Documents\app", "app")]
    [InlineData(@"C:\Users\me\source\repos\app", "app")]
    [InlineData(@"C:\Users\me\Documents\Codex\2026-12-20\app", "app")]
    [InlineData(@"C:\dev\app", "app")]
    [InlineData(@"C:\app", "app")]
    [InlineData("/home/me/app", "app")]
    [InlineData(@"\\wsl$\Ubuntu\home\me\app", "app")]
    [InlineData("/mnt/c/Users/me/app", "app")]
    public void ProjectFolder_UsesTheNearestParentThatTellsItApart(string path, string name) =>
        Assert.Equal(name, ProjectFolder.Name(path));

    [Fact]
    public void ProjectFolder_KnowsOnlyTheDefaultFolderOfTheHarness()
    {
        Assert.True(ProjectFolder.IsDefault(Harness));
        Assert.True(ProjectFolder.IsDefault("/home/me/deepseek-harness/default-workspace/"));
        Assert.False(ProjectFolder.IsDefault(@"C:\Users\me\projects\default-workspace"));
        Assert.False(ProjectFolder.IsDefault("default-workspace"));
        Assert.False(ProjectFolder.IsDefault(""));
    }

    private static IEnumerable<UsageEvent> NamedUsage(string? largest) =>
    [
        Event("1", ProviderId.DeepSeek, "big", largest, "deepseek-flash", 900, 50),
        Event("2", ProviderId.Codex, "s2", @"C:\Users\me\myproject\work\app", "gpt-6.3-astra", 300, 40),
        Event("3", ProviderId.Codex, "s3", @"C:\Users\me\apex44", "gpt-6.3-astra", 200, 30),
        Event("4", ProviderId.Codex, "s4", null, "gpt-6.3-astra", 100, 20)
    ];

    [Fact]
    public async Task Recap_RanksRealProjectsByTheirShortNames()
    {
        await WithStoreAsync(NamedUsage(Harness), async store =>
        {
            var engine = new AnalyticsEngine(PricingEngine.LoadDefault());
            var (start, end) = RecapPeriod.Month.IntervalContaining(Now);
            async Task<IReadOnlyList<UsageRecap.Ranked>> Projects(params ProjectGroup[] groups) =>
                (await engine.BuildRecapAsync(store, RecapPeriod.Month, start, end, "2026-12-01", groups, Now.AddDays(1)))!.Projects;

            var plain = await Projects();
            Assert.Equal(new[] { "myproject", "apex44" }, plain.Select(p => p.Name));
            Assert.Equal(0.2, plain[0].Share, precision: 6); // still of everything in the period

            var grouped = await Projects(new ProjectGroup("g", "日常问答", [Harness], Now));
            Assert.Equal(new[] { "日常问答", "myproject", "apex44" }, grouped.Select(p => p.Name));
        });
    }

    [Theory]
    [InlineData(Harness, "DeepSeek")]
    [InlineData(null, "DeepSeek")]
    [InlineData(@"C:\Users\me\myproject\work\app", "myproject")]
    public async Task Advice_NamesTheLargestSessionByProjectOrTool(string? path, string name)
    {
        await WithStoreAsync(NamedUsage(path), async store =>
        {
            var engine = new AnalyticsEngine(PricingEngine.LoadDefault());
            var report = await engine.BuildReportAsync(store, Now.AddHours(-2), Now.AddHours(1), true, [], []);
            // The largest session is the oldest one here, so the newest must not be mistaken for it.
            var advice = Assert.Single(UsageAdvice.Find(report, new SessionScan(report.Sessions), null, null), a => a.Kind == UsageAdviceKind.DominantSession);
            Assert.Equal("deepseek:big", advice.TargetId);
            Assert.StartsWith($"{name} ", advice.Body);
            Assert.Contains("60%", advice.Title);
        });
    }

    [Fact]
    public async Task Headline_KeepsTheNameOfAGroup()
    {
        await WithStoreAsync(NamedUsage(Harness), async store =>
        {
            var engine = new AnalyticsEngine(PricingEngine.LoadDefault());
            ProjectGroup[] groups = [new("g", "app", [@"C:\Users\me\myproject\work\app"], Now)];
            var report = await engine.BuildReportAsync(store, Now.AddHours(-2), Now.AddHours(1), true, groups, []);
            Assert.Equal("app", report.Sessions.Single(s => s.SessionId == "s2").Headline);
            Assert.Equal("Codex", report.Sessions.Single(s => s.SessionId == "s4").Headline);
            Assert.Equal(new[] { "app", "apex44" }, report.Projects.Where(p => p.IsChosenProject).Select(p => p.Headline));
        });
    }

    // -------------------------------------------------------------------------
    // Advice about a cheaper model
    // -------------------------------------------------------------------------

    [Fact]
    public async Task CheaperAlternative_SuggestsOnlyModelsWithAPublishedPrice()
    {
        static PricingRule Rule(string model, double price) => new(model, null, price, price, price, EffectiveDate: "2026-01-01", Source: "test");
        static CustomPricingRecord Custom(string model, double price) => new($"custom:{model}", null, model, price, price, price, 0, "2026-01-01", "", Now);

        // Codex runs codex-auto-review by itself. Nobody can choose it, and its only price is the one the user entered.
        async Task<string?> Suggested(string[] used, params CustomPricingRecord[] custom)
        {
            string? other = null;
            await WithStoreAsync(used.Select((m, i) => Event($"{i}", ProviderId.Codex, $"s{i}", null, m, 1_000_000, 10 + i)), async store =>
            {
                var engine = new AnalyticsEngine(new PricingEngine([Rule("gpt-6.3-astra", 10), Rule("gpt-6.2-sol", 2)], custom));
                var report = await engine.BuildReportAsync(store, Now.AddHours(-1), Now.AddHours(1), true, [], []);
                other = (await engine.CheaperAlternativeAsync(store, Now.AddHours(-1), Now.AddHours(1), null, [], report, Now))?.Other;
            });
            return other;
        }

        var review = Custom("codex-auto-review", 0.2);
        Assert.Equal(ModelCompany.OpenAI, ModelCompanyExtensions.Classify("codex-auto-review", null));
        Assert.Equal("gpt-6.2-sol", await Suggested(["gpt-6.3-astra", "gpt-6.2-sol", "codex-auto-review"], review));
        Assert.Null(await Suggested(["gpt-6.3-astra", "codex-auto-review"], review));
        Assert.Equal("gpt-6.2-sol", await Suggested(["gpt-6.3-astra", "gpt-6.2-sol"], Custom("gpt-6.2-sol", 1)));
    }

    [Fact]
    public async Task CheaperAlternative_IsWordedAsAnEstimateInBothLanguages()
    {
        await WithStoreAsync(NamedUsage(null).Select(e => e with { InputTokens = e.InputTokens * 10_000, TotalTokens = e.TotalTokens * 10_000 }), async store =>
        {
            var engine = new AnalyticsEngine(PricingEngine.LoadDefault());
            var report = await engine.BuildReportAsync(store, Now.AddHours(-2), Now.AddHours(1), true, [], []);
            var usd = report.Cost.EstimatedApiEquivalentUsd;
            Assert.True(usd > 1);
            UsageAdvice Advice() => Assert.Single(
                UsageAdvice.Find(report, new SessionScan(report.Sessions), null, ("model-a", usd * 0.5, "model-b", usd * 0.1)),
                a => a.Kind == UsageAdviceKind.ExpensiveModel);
            try
            {
                Assert.StartsWith("model-a 占估算费用的 50%", Advice().Title);
                Assert.StartsWith("同样的用量换成你也在用的 model-b，按标价约 ", Advice().Body);
                PulseLocalization.Select(AppLanguage.English);
                Assert.StartsWith("model-a makes up 50% of the estimated cost", Advice().Title);
                Assert.StartsWith("At the list price of model-b", Advice().Body);
            }
            finally { PulseLocalization.Select(AppLanguage.Chinese); }
        });
    }
}
