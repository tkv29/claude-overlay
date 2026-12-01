import Foundation

/// Encouraging one-liners the companion says when it starts. A different one every time:
/// recently used lines are remembered and skipped, and openers vary with time of day and weekday.
enum Greetings {
    static var enabled: Bool { Prefs.d.object(forKey: "cheerOnStart") as? Bool ?? true }

    /// Minutes of continuous activity before a pause reminder (0 = off).
    static var breakInterval: Double { Prefs.d.object(forKey: "breakInterval") as? Double ?? 90 }

    /// Pick from a pool, skipping the most recently used ones (remembered across launches).
    private static func pick(_ pool: [String], key: String, memory: Int) -> String {
        var recent = Prefs.d.array(forKey: key) as? [Int] ?? []
        let fresh = pool.indices.filter { !recent.contains($0) }
        let index = (fresh.isEmpty ? Array(pool.indices) : fresh).randomElement() ?? 0
        recent.append(index)
        if recent.count > memory { recent.removeFirst(recent.count - memory) }
        Prefs.d.set(recent, forKey: key)
        return pool[index]
    }

    /// A gentle reminder to pause, breathe and take some time.
    static func nextBreak() -> String {
        let name = Prefs.d.string(forKey: "userName")?.nonEmpty
        let line = pick(breakLines, key: "recentBreaks", memory: 20)
        return name.map { "\($0), \(line.prefix(1).lowercased())\(line.dropFirst())" } ?? line
    }

    static func next(now: Date = Date()) -> String {
        let name = Prefs.d.string(forKey: "userName")?.nonEmpty
        let line = pick(lines, key: "recentGreetings", memory: 40)
        // Sometimes lead with an opener that fits the moment (and the user's name, if set).
        if Bool.random() || name != nil, let opener = opener(for: now, name: name) {
            return "\(opener) \(line)"
        }
        return line
    }

    private static func opener(for date: Date, name: String?) -> String? {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: date)
        let weekday = cal.component(.weekday, from: date) // 1 = Sunday
        let who = name.map { ", \($0)" } ?? ""

        var options: [String] = []
        switch hour {
        case 5..<12: options += ["Good morning\(who)!", "Morning\(who)!", "Rise and shine\(who)!"]
        case 12..<17: options += ["Good afternoon\(who)!", "Hey\(who)!", "Afternoon\(who)!"]
        case 17..<22: options += ["Good evening\(who)!", "Evening\(who)!", "Hey there\(who)!"]
        default: options += ["Burning the midnight oil\(who)?", "Still at it\(who)?", "Late-night mode\(who)!"]
        }
        switch weekday {
        case 2: options += ["Fresh week\(who)!", "Happy Monday\(who)!"]
        case 4: options += ["Halfway through the week\(who)!"]
        case 6: options += ["Happy Friday\(who)!", "Friday energy\(who)!"]
        case 1, 7: options += ["Weekend hustle\(who)?", "Even on the weekend\(who)!"]
        default: break
        }
        if name != nil { options += ["Hi\(who)!", "Hey\(who)!"] }
        return options.randomElement()
    }

    static let lines: [String] = [
        "You're going to do great today.",
        "Whatever you're working on – you've got this.",
        "Small steps still move you forward. Let's go!",
        "You've solved harder things than this. Easy.",
        "Today is a good day to ship something.",
        "Your ideas are worth building. Let's make one happen.",
        "Progress over perfection – and you're making plenty.",
        "Deep breath. You know more than you think.",
        "One task at a time and you'll be amazed where the day ends.",
        "You bring the vision, I'll help with the busywork.",
        "Every expert was once a beginner who kept going. Keep going!",
        "Your future self is already proud of today's you.",
        "Big things start with a first click. Let's click.",
        "You're doing better than you give yourself credit for.",
        "Focus mode: on. Greatness: loading…",
        "Let's turn that to-do list into a ta-da list.",
        "You make hard things look doable. Let's do one now.",
        "Momentum is on your side today.",
        "Clear head, bold moves. You've got the right stuff.",
        "Mistakes are just drafts. Draft boldly!",
        "You don't have to be perfect – just keep showing up. You are.",
        "Something you do today will make a real difference.",
        "Trust your judgment – it's gotten you this far.",
        "Let's make today the kind of day you'll brag about.",
        "Ready when you are. And you're more ready than you think.",
        "The hardest part is starting – and you just did.",
        "You've got good instincts. Use them today.",
        "Chaos in, clarity out. That's your specialty.",
        "Even on slow days, you're moving forward.",
        "Your curiosity is a superpower. Point it at something fun.",
        "You're the kind of person who figures things out.",
        "Let's knock out the thing you've been putting off. Together.",
        "Good work compounds. You're stacking it up nicely.",
        "Stay kind to yourself – great work comes from a calm mind.",
        "You've got a knack for this. Let's prove it again.",
        "Today's plan: be awesome, take breaks, drink water.",
        "Whatever's on your plate, we'll slice it into bite-size pieces.",
        "Your energy is contagious. Let's put it to work.",
        "There's no problem here we can't break down.",
        "You didn't come this far to only come this far.",
        "Shine on – the world needs what you're building.",
        "Ambitious goal? Perfect. Those are the fun ones.",
        "Fresh start, fresh focus. Let's go.",
        "Celebrate the small wins today – they add up fast.",
        "You're capable of more than this to-do list. Crush it anyway.",
        "Your best ideas are still ahead of you.",
        "Every message you send me is a step closer to done.",
        "Confidence check: you're doing great. Proceed.",
        "Hard day or easy day – you've handled both before.",
        "Let's make something you're proud of.",
        "You think clearly under pressure. Today's no exception.",
        "Brilliant people take breaks too. Remember that later!",
        "You're one good decision away from a great day.",
        "Keep going – the finish line is closer than it looks.",
        "Here's to doing the thing, not just thinking about it!",
        "I believe in you – and so do your results.",
        "Make it simple, make it work, make it shine. In that order.",
        "Your attention to detail is about to pay off.",
        "Let's be productive and still have fun doing it.",
        "Today you get to build, learn and win. Not bad!",
    ]

    static let breakLines: [String] = [
        "You've been at it for a while. Time for a short pause – stand up and stretch?",
        "Breathe in for 4, hold for 4, out for 6. Twice. I'll wait.",
        "Quick break? Look at something far away for 20 seconds – your eyes will thank you.",
        "Pause. Roll your shoulders, unclench your jaw, take a slow breath.",
        "Great focus! Now grab some water – hydrated brains work better.",
        "Time to step away for a few minutes. The work will still be here.",
        "A short walk now = sharper thinking later. Go on, I'll guard the screen.",
        "Take a moment. Three deep breaths – in through the nose, slowly out.",
        "You've earned a breather. Five minutes, no screens.",
        "Rest is part of the work. Take a little break.",
        "Pause and check in with yourself: how are you feeling right now?",
        "Stand up, stretch your arms up high, and take a long breath.",
        "Let your mind wander for a minute – good ideas love a pause.",
        "Time out! Get some fresh air or a cup of tea.",
        "Close your eyes for 30 seconds and just breathe. That's it.",
        "You don't have to rush. Slow down, breathe, then continue.",
        "Little reminder: be as kind to yourself as you'd be to a friend. Take a pause.",
        "Shoulders down, breathe out. Take your time – you're doing well.",
        "Step away, move a little, come back fresh. Deal?",
        "Box breathing break: 4 in, 4 hold, 4 out, 4 hold. Repeat 3 times.",
        "Your best work comes from a rested mind. Take five.",
        "Pause for a sip of water and a stretch – then onwards!",
        "Breathe. Whatever's on your list can wait two minutes.",
        "Give your eyes a rest – look out the window for a bit.",
    ]
}
