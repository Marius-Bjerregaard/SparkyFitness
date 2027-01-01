import Foundation

public struct Today: Sendable, Equatable {
    public struct Amount: Sendable, Equatable {
        public var value: Double
        public var goal: Double

        public init(value: Double, goal: Double) {
            self.value = value
            self.goal = goal
        }

        /// 0 to 1. Eating past a goal fills the bar and nothing more.
        public var progress: Double {
            goal > 0 ? min(max(value / goal, 0), 1) : 0
        }
    }

    public var calories: Amount
    public var protein: Amount
    public var waterML: Amount

    public init(calories: Amount, protein: Amount, waterML: Amount) {
        self.calories = calories
        self.protein = protein
        self.waterML = waterML
    }

    /// Reads `GET /api/daily-summary` as the official apps do.
    init(_ summary: JSONValue) {
        let goals = summary["goals"]
        let adjusted = summary["adjustedGoals"]
        let balance = summary["calorieBalance"]
        let eatenProtein = (summary["foodEntries"]?.array ?? []).reduce(0) { sum, entry in
            let serving = entry["serving_size"]?.double ?? 0
            guard serving > 0 else { return sum }
            return sum + (entry["protein"]?.double ?? 0) * (entry["quantity"]?.double ?? 0)
                / serving
        }
        calories = Amount(
            value: balance?["eaten"]?.double ?? 0,
            goal: balance?["goal"]?.double ?? goals?["calories"]?.double ?? 0)
        protein = Amount(
            value: eatenProtein + (summary["supplementTotals"]?["protein"]?.double ?? 0),
            goal: adjusted?["protein"]?.double ?? goals?["protein"]?.double ?? 0)
        waterML = Amount(
            value: summary["waterIntake"]?.double ?? 0,
            goal: goals?["water_goal_ml"]?.double ?? 0)
    }
}
