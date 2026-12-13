import Foundation

/// "5 km to mi", "70f", "1.5 gb in mb". A unit alone converts to its usual counterpart
/// (km and mi, kg and lb, °C and °F); units without one need an explicit target.
public enum UnitConversion {
    struct Entry {
        let symbol: String
        let unit: Dimension
        let aliases: [String]
        /// Symbol of the unit a bare "5 km" converts to.
        let counterpart: String?
    }

    public struct Result: Equatable {
        public let amount: Double
        public let from: String
        public let value: Double
        public let to: String
    }

    public static func convert(_ query: String) -> Result? {
        let text = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard let match = text.firstMatch(of: /^(-?(?:\d[\d,]*(?:\.\d+)?|\.\d+))\s*(.+)$/),
              let amount = Double(match.1.replacingOccurrences(of: ",", with: "")) else { return nil }
        let rest = String(match.2).trimmingCharacters(in: .whitespaces)

        for connector in [" to ", " into ", " as ", " in ", " -> ", " = "] {
            var searchStart = rest.startIndex
            while let range = rest.range(of: connector, range: searchStart..<rest.endIndex) {
                let left = rest[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                let right = rest[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if let from = entry(left), let to = entry(right), compatible(from, to) {
                    return result(amount, from, to)
                }
                searchStart = range.upperBound
            }
        }
        guard let from = entry(rest), let symbol = from.counterpart, let to = bySymbol[symbol] else { return nil }
        return result(amount, from, to)
    }

    private static func result(_ amount: Double, _ from: Entry, _ to: Entry) -> Result {
        let value = Measurement(value: amount, unit: from.unit).converted(to: to.unit).value
        return Result(amount: amount, from: from.symbol, value: value, to: to.symbol)
    }

    private static func compatible(_ a: Entry, _ b: Entry) -> Bool {
        a.symbol != b.symbol && type(of: a.unit) == type(of: b.unit)
    }

    private static func entry(_ name: String) -> Entry? {
        byAlias[name.replacingOccurrences(of: "  ", with: " ")]
    }

    private static let bySymbol: [String: Entry] = Dictionary(entries.map { ($0.symbol, $0) }, uniquingKeysWith: { a, _ in a })

    private static let byAlias: [String: Entry] = {
        var map: [String: Entry] = [:]
        for entry in entries {
            for alias in [entry.symbol.lowercased()] + entry.aliases where map[alias] == nil {
                map[alias] = entry
            }
        }
        return map
    }()

    private static let days = UnitDuration(symbol: "d", converter: UnitConverterLinear(coefficient: 86_400))
    private static let weeks = UnitDuration(symbol: "wk", converter: UnitConverterLinear(coefficient: 604_800))

    // No bare "k", "d" or "p": "4k" or "2d" are more often app names than units.
    private static let entries: [Entry] = [
        Entry(symbol: "mm", unit: UnitLength.millimeters, aliases: ["millimeter", "millimeters", "millimetre", "millimetres"], counterpart: "in"),
        Entry(symbol: "cm", unit: UnitLength.centimeters, aliases: ["centimeter", "centimeters", "centimetre", "centimetres"], counterpart: "in"),
        Entry(symbol: "m", unit: UnitLength.meters, aliases: ["meter", "meters", "metre", "metres"], counterpart: "ft"),
        Entry(symbol: "km", unit: UnitLength.kilometers, aliases: ["kms", "kilometer", "kilometers", "kilometre", "kilometres"], counterpart: "mi"),
        Entry(symbol: "in", unit: UnitLength.inches, aliases: ["inch", "inches", "\""], counterpart: "cm"),
        Entry(symbol: "ft", unit: UnitLength.feet, aliases: ["foot", "feet", "'"], counterpart: "m"),
        Entry(symbol: "yd", unit: UnitLength.yards, aliases: ["yds", "yard", "yards"], counterpart: "m"),
        Entry(symbol: "mi", unit: UnitLength.miles, aliases: ["mile", "miles"], counterpart: "km"),
        Entry(symbol: "nmi", unit: UnitLength.nauticalMiles, aliases: ["nautical mile", "nautical miles"], counterpart: "km"),

        Entry(symbol: "mg", unit: UnitMass.milligrams, aliases: ["milligram", "milligrams"], counterpart: nil),
        Entry(symbol: "g", unit: UnitMass.grams, aliases: ["gram", "grams", "gramme", "grammes"], counterpart: "oz"),
        Entry(symbol: "kg", unit: UnitMass.kilograms, aliases: ["kgs", "kilo", "kilos", "kilogram", "kilograms"], counterpart: "lb"),
        Entry(symbol: "t", unit: UnitMass.metricTons, aliases: ["tonne", "tonnes"], counterpart: nil),
        Entry(symbol: "oz", unit: UnitMass.ounces, aliases: ["ounce", "ounces"], counterpart: "g"),
        Entry(symbol: "lb", unit: UnitMass.pounds, aliases: ["lbs", "pound", "pounds"], counterpart: "kg"),
        Entry(symbol: "st", unit: UnitMass.stones, aliases: ["stone", "stones"], counterpart: "kg"),

        Entry(symbol: "°C", unit: UnitTemperature.celsius, aliases: ["c", "°c", "degc", "celsius", "centigrade"], counterpart: "°F"),
        Entry(symbol: "°F", unit: UnitTemperature.fahrenheit, aliases: ["f", "°f", "degf", "fahrenheit"], counterpart: "°C"),
        Entry(symbol: "K", unit: UnitTemperature.kelvin, aliases: ["kelvin"], counterpart: "°C"),

        Entry(symbol: "ml", unit: UnitVolume.milliliters, aliases: ["mls", "milliliter", "milliliters", "millilitre", "millilitres"], counterpart: "fl oz"),
        Entry(symbol: "l", unit: UnitVolume.liters, aliases: ["liter", "liters", "litre", "litres"], counterpart: "gal"),
        Entry(symbol: "tsp", unit: UnitVolume.teaspoons, aliases: ["teaspoon", "teaspoons"], counterpart: nil),
        Entry(symbol: "tbsp", unit: UnitVolume.tablespoons, aliases: ["tablespoon", "tablespoons"], counterpart: nil),
        Entry(symbol: "cup", unit: UnitVolume.cups, aliases: ["cups"], counterpart: nil),
        Entry(symbol: "fl oz", unit: UnitVolume.fluidOunces, aliases: ["floz", "fluid ounce", "fluid ounces"], counterpart: "ml"),
        Entry(symbol: "pt", unit: UnitVolume.pints, aliases: ["pint", "pints"], counterpart: "l"),
        Entry(symbol: "qt", unit: UnitVolume.quarts, aliases: ["quart", "quarts"], counterpart: "l"),
        Entry(symbol: "gal", unit: UnitVolume.gallons, aliases: ["gallon", "gallons"], counterpart: "l"),

        Entry(symbol: "km/h", unit: UnitSpeed.kilometersPerHour, aliases: ["kph", "kmh", "kmph", "km/hr"], counterpart: "mph"),
        Entry(symbol: "mph", unit: UnitSpeed.milesPerHour, aliases: [], counterpart: "km/h"),
        Entry(symbol: "m/s", unit: UnitSpeed.metersPerSecond, aliases: ["mps"], counterpart: "km/h"),
        Entry(symbol: "kn", unit: UnitSpeed.knots, aliases: ["kt", "kts", "knot", "knots"], counterpart: "km/h"),

        Entry(symbol: "m²", unit: UnitArea.squareMeters, aliases: ["m2", "sqm", "sq m", "square meter", "square meters", "square metre", "square metres"], counterpart: "ft²"),
        Entry(symbol: "ft²", unit: UnitArea.squareFeet, aliases: ["ft2", "sqft", "sq ft", "square foot", "square feet"], counterpart: "m²"),
        Entry(symbol: "km²", unit: UnitArea.squareKilometers, aliases: ["km2", "sq km"], counterpart: "mi²"),
        Entry(symbol: "mi²", unit: UnitArea.squareMiles, aliases: ["mi2", "sq mi", "square mile", "square miles"], counterpart: "km²"),
        Entry(symbol: "ha", unit: UnitArea.hectares, aliases: ["hectare", "hectares"], counterpart: "acres"),
        Entry(symbol: "acres", unit: UnitArea.acres, aliases: ["acre", "ac"], counterpart: "ha"),

        Entry(symbol: "B", unit: UnitInformationStorage.bytes, aliases: ["byte", "bytes"], counterpart: nil),
        Entry(symbol: "KB", unit: UnitInformationStorage.kilobytes, aliases: ["kilobyte", "kilobytes"], counterpart: nil),
        Entry(symbol: "MB", unit: UnitInformationStorage.megabytes, aliases: ["megabyte", "megabytes"], counterpart: nil),
        Entry(symbol: "GB", unit: UnitInformationStorage.gigabytes, aliases: ["gigabyte", "gigabytes"], counterpart: nil),
        Entry(symbol: "TB", unit: UnitInformationStorage.terabytes, aliases: ["terabyte", "terabytes"], counterpart: nil),
        Entry(symbol: "KiB", unit: UnitInformationStorage.kibibytes, aliases: [], counterpart: nil),
        Entry(symbol: "MiB", unit: UnitInformationStorage.mebibytes, aliases: [], counterpart: nil),
        Entry(symbol: "GiB", unit: UnitInformationStorage.gibibytes, aliases: [], counterpart: nil),

        Entry(symbol: "s", unit: UnitDuration.seconds, aliases: ["sec", "secs", "second", "seconds"], counterpart: nil),
        Entry(symbol: "min", unit: UnitDuration.minutes, aliases: ["mins", "minute", "minutes"], counterpart: nil),
        Entry(symbol: "h", unit: UnitDuration.hours, aliases: ["hr", "hrs", "hour", "hours"], counterpart: nil),
        Entry(symbol: "days", unit: days, aliases: ["day"], counterpart: nil),
        Entry(symbol: "weeks", unit: weeks, aliases: ["wk", "wks", "week"], counterpart: nil),
    ]
}
