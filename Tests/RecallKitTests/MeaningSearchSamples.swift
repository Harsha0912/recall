/// The labelled set behind the model choice in DECISIONS.md: 40 short
/// screen-text passages and 20 questions a person might type, each with the
/// passage it should find. Most questions share no word with their passage,
/// which is exactly where keyword search fails and meaning search helps.
enum MeaningSearchSamples {
    struct Passage {
        let app: String
        let title: String
        let text: String
    }

    struct Question {
        let query: String
        /// The index in `passages` of the passage that answers it.
        let expected: Int
    }

    static let passages: [Passage] = [
        Passage(
            app: "Safari",
            title: "Flight confirmation - United",
            text:
                "Your trip is confirmed. SFO to JFK, departing Friday Dec 12 at 7:05 AM, seat 23C. Confirmation number KX9P2L. Checked bag allowance: 1."
        ),
        Passage(
            app: "Mail",
            title: "Re: Q3 budget review",
            text:
                "Hi team, finance wants the revised spreadsheet by Thursday. Marketing spend is 12% over plan, mostly from the conference sponsorship. Please trim travel."
        ),
        Passage(
            app: "Xcode",
            title: "RecallStorage - Database.swift",
            text:
                "error: cannot convert value of type 'Int32' to expected argument type 'Int'. sqlite3_bind_int64(handle, position, value)"
        ),
        Passage(
            app: "Slack",
            title: "#design",
            text:
                "Maya: I pushed the new onboarding screens to Figma. Can someone check the contrast on the dark mode buttons? The grey text is hard to read."
        ),
        Passage(
            app: "Safari",
            title: "Banana bread recipe - Allrecipes",
            text:
                "3 ripe bananas, 1/3 cup melted butter, 3/4 cup sugar, 1 egg, 1 tsp baking soda, 1.5 cups flour. Bake at 350F for 60 minutes."
        ),
        Passage(
            app: "Terminal",
            title: "zsh - git",
            text:
                "fatal: refusing to merge unrelated histories. hint: use --allow-unrelated-histories"
        ),
        Passage(
            app: "Calendar",
            title: "Week of Dec 8",
            text:
                "Dentist appointment, Dr. Patel, Tuesday 3:30 PM, 450 Castro St. Bring insurance card."
        ),
        Passage(
            app: "Notes",
            title: "Apartment hunting",
            text:
                "2BR on Valencia, $3,900/month, in-unit laundry, no parking. Landlord replies slowly. 1BR on 24th St, $2,800, sunny, cats allowed."
        ),
        Passage(
            app: "Safari",
            title: "Swift concurrency: actors - Swift.org",
            text:
                "Actors protect their mutable state by allowing only one task at a time to access it. Calls from outside must use await."
        ),
        Passage(
            app: "Messages",
            title: "Mom",
            text:
                "Don't forget grandma's birthday is on Sunday! She'd love flowers, maybe tulips. Call her in the morning."
        ),
        Passage(
            app: "Zoom",
            title: "Weekly sync",
            text:
                "Action items: Arjun to fix the login crash on iOS 17, Priya to write the release notes, ship version 2.3 next Wednesday."
        ),
        Passage(
            app: "Safari",
            title: "Amazon.com: Order #112-4432",
            text:
                "Arriving tomorrow: Logitech MX Master 3S wireless mouse, $99.99. Return window closes Jan 31."
        ),
        Passage(
            app: "Preview",
            title: "W-2 2025.pdf",
            text:
                "Wages, tips, other compensation 84,500.00. Federal income tax withheld 12,340.00. Employer: Acme Corp."
        ),
        Passage(
            app: "Safari",
            title: "How to repot a monstera - The Sill",
            text:
                "Choose a pot 2 inches wider. Water the day before. Loosen the roots gently and use chunky aroid mix with bark and perlite."
        ),
        Passage(
            app: "Code",
            title: "train.py",
            text:
                "loss: 0.4123  val_loss: 0.6981  epoch 14/50. Validation loss keeps rising while training loss falls; consider early stopping or dropout."
        ),
        Passage(
            app: "Safari",
            title: "Weather - San Francisco",
            text:
                "Tonight: heavy rain, 90% chance, wind gusts up to 40 mph. Flood watch in effect until Thursday morning."
        ),
        Passage(
            app: "Mail",
            title: "Your electricity bill is ready",
            text:
                "PG&E statement: amount due $184.27 by December 20. Usage up 23% compared to last month."
        ),
        Passage(
            app: "Safari",
            title: "Hacker News",
            text:
                "Show HN: I built a tiny SQLite extension for vector search. 312 points, 87 comments."
        ),
        Passage(
            app: "Slack",
            title: "#oncall",
            text:
                "PagerDuty: api-gateway p99 latency above 2s for 10 minutes. Rolling back deploy 4417 now."
        ),
        Passage(
            app: "Books",
            title: "Atomic Habits",
            text:
                "You do not rise to the level of your goals. You fall to the level of your systems. Make it obvious, attractive, easy and satisfying."
        ),
        Passage(
            app: "Safari",
            title: "Pottery class signup - Clay Studio",
            text:
                "Wheel throwing for beginners, six Thursday evenings starting January 8, $320 including clay and firing."
        ),
        Passage(
            app: "Numbers",
            title: "Running log",
            text:
                "Mon 5K 27:40, Wed intervals 6x400m, Sat long run 14K 1:21:05. Left knee sore after Saturday."
        ),
        Passage(
            app: "Safari",
            title: "Kyoto itinerary - Japan Guide",
            text:
                "Day 2: Fushimi Inari early morning to avoid crowds, then Tofuku-ji, lunch at Nishiki Market, evening walk in Gion."
        ),
        Passage(
            app: "Mail",
            title: "Offer letter - Northwind",
            text:
                "We are pleased to offer you the role of Senior Engineer with a base salary of $185,000 and a start date of February 2."
        ),
        Passage(
            app: "Terminal",
            title: "npm",
            text:
                "npm ERR! code ERESOLVE unable to resolve dependency tree. peer react@^17 from react-router@5"
        ),
        Passage(
            app: "Safari",
            title: "Car insurance quote - Geico",
            text:
                "6-month premium $612 for 2019 Honda Civic, liability 100/300, collision deductible $500."
        ),
        Passage(
            app: "Notes",
            title: "Gift ideas",
            text:
                "Dad: noise cancelling headphones. Sam: board game Wingspan. Lily: watercolor set."
        ),
        Passage(
            app: "Safari",
            title: "Python docs - asyncio",
            text:
                "asyncio.gather runs awaitable objects concurrently. If return_exceptions is False, the first raised exception propagates."
        ),
        Passage(
            app: "Messages",
            title: "Landlord",
            text:
                "The plumber will come Thursday between 10 and 2 to fix the leaking kitchen sink. Please leave the door unlocked."
        ),
        Passage(
            app: "Safari",
            title: "Vet clinic - Bark & Purr",
            text:
                "Biscuit is due for her rabies booster and annual checkup. Book online or call (415) 555-0199."
        ),
        Passage(
            app: "Slack",
            title: "#general",
            text: "Office will be closed Monday for the holiday. Happy Thanksgiving everyone!"
        ),
        Passage(
            app: "Safari",
            title: "Mortgage calculator",
            text:
                "Loan $720,000 at 6.25% for 30 years: monthly payment $4,433. Total interest $875,000."
        ),
        Passage(
            app: "Figma",
            title: "Logo explorations v3",
            text:
                "Option B: rounded wordmark, teal and coral palette. Feedback: too playful for a bank client."
        ),
        Passage(
            app: "Safari",
            title: "Stack Overflow - CSS grid",
            text:
                "To center a div both ways, set the parent to display: grid and place-items: center."
        ),
        Passage(
            app: "Podcasts",
            title: "Huberman Lab - Sleep",
            text:
                "Get morning sunlight within an hour of waking, avoid caffeine after 2 PM, keep the bedroom cool around 65F."
        ),
        Passage(
            app: "Mail",
            title: "Library hold available",
            text:
                "The book 'Project Hail Mary' is ready for pickup at the Mission branch until December 15."
        ),
        Passage(
            app: "Safari",
            title: "DMV appointment",
            text:
                "Driver license renewal, Thursday Dec 11 at 9:20 AM, San Francisco DMV, 1377 Fell St. Bring proof of address."
        ),
        Passage(
            app: "Terminal",
            title: "docker",
            text:
                "Error response from daemon: driver failed programming external connectivity: port 5432 is already allocated"
        ),
        Passage(
            app: "Safari",
            title: "Gym membership - Equinox",
            text:
                "Your membership will renew on January 1 at $265/month. Cancel at least 30 days before renewal."
        ),
        Passage(
            app: "Notes",
            title: "Book club",
            text:
                "Next pick: The Remains of the Day. Meeting at Ana's place on the 18th, bring snacks."
        ),
    ]

    static let questions: [Question] = [
        Question(query: "when does my plane leave for New York", expected: 0),
        Question(query: "we spent too much on advertising", expected: 1),
        Question(query: "type mismatch compile error in the database code", expected: 2),
        Question(query: "buttons hard to see in night theme", expected: 3),
        Question(query: "how long to bake the banana loaf", expected: 4),
        Question(query: "git won't combine two repos with different history", expected: 5),
        Question(query: "teeth cleaning appointment", expected: 6),
        Question(query: "flat that allows pets", expected: 7),
        Question(query: "how do actors keep state safe across threads", expected: 8),
        Question(query: "present for my grandmother", expected: 9),
        Question(query: "who is fixing the sign-in crash", expected: 10),
        Question(query: "when will the computer mouse be delivered", expected: 11),
        Question(query: "how much tax was taken from my salary last year", expected: 12),
        Question(query: "moving my houseplant to a bigger container", expected: 13),
        Question(query: "model is overfitting", expected: 14),
        Question(query: "storm forecast for tonight", expected: 15),
        Question(query: "power bill amount", expected: 16),
        Question(query: "car policy price", expected: 25),
        Question(query: "service outage and rollback", expected: 18),
        Question(query: "advice about building good routines", expected: 19),
    ]
}
