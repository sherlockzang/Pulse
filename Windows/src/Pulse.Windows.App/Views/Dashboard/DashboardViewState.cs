using Pulse.Core.Aggregation;
using Pulse.Core.Pricing;

namespace Pulse.Windows.App.Views.Dashboard;

/// <summary>
/// Per-MainWindow view state replacing the previous global static fields in DashboardPageBuilder.
/// Closing and reopening MainWindow resets cleanly instead of leaking stale selections.
/// </summary>
public sealed class DashboardViewState
{
    public int OverviewTabIndex { get; set; }
    public int InsightsTabIndex { get; set; }
    public bool OverviewByCompany { get; set; }
    public int DailyPage { get; set; }
    public string? SelectedSessionId { get; set; }
    public int SessionSortIndex { get; set; }
    public SessionFlag? ActiveSessionFlag { get; set; }
    public DateTime ActivityDay { get; set; } = DateTime.Today;
    public bool TrendZoomExpanded { get; set; }
    public TrendScale TrendScale { get; set; } = TrendScale.Day;
    public string? PinnedTrendBinId { get; set; }
    public int? TrendZoomStart { get; set; }
    public int? TrendZoomEnd { get; set; }
    public string? InspectedDayKey { get; set; }
    public int ProjectSortIndex { get; set; }
    public int ProjectTopN { get; set; } = 10;

    // Cost Simulator state
    public string? CostSimScopeModel { get; set; } // null = all usage
    public CostSimulation? LastSimulation { get; set; }
    public bool IsSimulating { get; set; }

    // Recap state
    public RecapPeriod RecapPeriod { get; set; } = RecapPeriod.Week;
    public int RecapOffset { get; set; }
    public UsageRecap? CurrentRecap { get; set; }
    public string? RecapLoadedKey { get; set; }
    public bool RecapLoading { get; set; }
    public bool RecapCardDark { get; set; } = true;
    public bool RecapIncludeProjects { get; set; }
    public string RecapSignature { get; set; } = "";
}
