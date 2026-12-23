using Pulse.Core.Aggregation;
using Pulse.Core.Domain;

namespace Pulse.Core.Pricing;

/// <summary>
/// What recorded usage would cost at the list prices of other models.
/// Token counts stay as recorded; different models tokenize and cache differently, so this compares prices, not bills.
/// </summary>
public sealed class CostSimulation
{
    public sealed record Row(string Model, PricingRule? Rule, double Usd)
    {
        public ModelCompany Company => ModelCompanyExtensions.Classify(Model, null);
    }

    public ModelUse Actual { get; set; }
    public int Calls { get; set; }
    public IReadOnlyList<Row> Rows { get; set; } = [];

    public double? Difference(Row row) =>
        row.Rule is null || Actual.UnpricedTokens > 0 || Actual.Tokens == 0 ? null : row.Usd - Actual.Usd;
}
