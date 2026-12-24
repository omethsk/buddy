import Foundation

enum SeedData {
    private static func m(_ h: Int, _ min: Int) -> Int { h * 60 + min }

    // Calendar weekdays
    private static let sun = 1, mon = 2, tue = 3, wed = 4, thu = 5, fri = 6, sat = 7

    static func schedule() -> Schedule {
        var b: [Block] = []
        func add(_ day: Int, _ s: Int, _ e: Int, _ title: String, _ cat: Category, alert: Int? = 5) {
            b.append(Block(weekday: day, start: s, end: e, title: title, category: cat, alertMinutesBefore: alert))
        }

        // A simple example week; replace it with your own in the app.
        for d in [mon, tue, wed, thu, fri] {
            add(d, m(7, 0), m(7, 15), "Wake up + stretch", .exercise)
            add(d, m(8, 30), m(15, 0), "School", .school)
            add(d, m(15, 30), m(16, 30), "Homework", .study)
            add(d, m(19, 0), m(20, 0), "Dinner", .meals)
        }
        for d in [sun, mon, tue, wed, thu, fri, sat] {
            add(d, m(22, 30), m(23, 0), "Wind down, sleep by 11", .sleep)
        }
        add(mon, m(17, 0), m(18, 30), "Gym", .gym)
        add(wed, m(17, 0), m(18, 30), "Gym", .gym)
        add(fri, m(17, 0), m(18, 30), "Gym", .gym)
        add(tue, m(16, 30), m(18, 0), "Maths class", .classes)
        add(thu, m(16, 30), m(18, 0), "Science class", .classes)
        add(sat, m(10, 0), m(12, 0), "Projects / free choice", .projects)
        add(sun, m(10, 0), m(11, 0), "Plan the week", .rest)

        return Schedule(blocks: b)
    }
}
